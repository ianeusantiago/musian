#include "instruments/instrument_base.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace musian {

InstrumentBase::InstrumentBase(int sampleRate, std::span<const float> defaults)
    : sr_(std::max(1, sampleRate)),
      fadeFrames_(std::max(1, sr_ / 100)),
      bufL_(kMaxBlock),
      bufR_(kMaxBlock),
      smoothA_(static_cast<float>(1.0 - std::exp(-static_cast<double>(kTick) / (0.01 * sr_)))),
      ctl_(defaults.begin(), defaults.end()),
      dirty_(defaults.size(), 0),
      target_(ctl_),
      sm_(ctl_),
      knob_(ctl_),
      live_(ctl_),
      liveKnob_(ctl_),
      events_(kMaxEvents),
      gain_(kMaxBlock) {}

// ---------------------------------------------------------------- control

bool InstrumentBase::setParam(int index, float v) {
  if (index < 0 || index >= paramCount() || !(v >= 0.f && v <= 1.f)) return false;
  ctl_[static_cast<size_t>(index)] = v;
  flushParams();
  // Never let an older retried value overtake this one: queue behind it.
  if (anyDirty_ || !q_.push({index, v})) {
    dirty_[static_cast<size_t>(index)] = 1;
    anyDirty_ = true;
  }
  return true;
}

float InstrumentBase::param(int index) const {
  return index >= 0 && index < paramCount() ? ctl_[static_cast<size_t>(index)] : 0.f;
}

void InstrumentBase::flushParams() {
  if (!anyDirty_) return;
  for (size_t i = 0; i < dirty_.size(); ++i) {
    if (!dirty_[i]) continue;
    if (!q_.push({static_cast<int>(i), ctl_[i]})) return;
    dirty_[i] = 0;
  }
  anyDirty_ = false;
}

// ---------------------------------------------------------------- audio

void InstrumentBase::push(const Event& e) {
  if (nEvents_ >= kMaxEvents) return;
  int i = nEvents_++;
  for (; i > 0 && events_[static_cast<size_t>(i - 1)].offset > e.offset; --i)
    events_[static_cast<size_t>(i)] = events_[static_cast<size_t>(i - 1)];
  events_[static_cast<size_t>(i)] = e;
}

void InstrumentBase::noteOn(int offset, int pitch, float velocity, int64_t lengthFrames, float volMul, float panOff,
                            const NoteExtra* extra) {
  Event e;
  if (extra) {
    e.x = *extra;
    if (!std::isfinite(e.x.fine)) e.x.fine = 0.0;
    if (!(std::isfinite(e.x.releaseMul) && e.x.releaseMul > 0.f)) e.x.releaseMul = 1.f;
    e.x.cutoffOff = std::isfinite(e.x.cutoffOff) ? std::clamp(e.x.cutoffOff, -1.f, 1.f) : 0.f;
    e.x.resOff = std::isfinite(e.x.resOff) ? std::clamp(e.x.resOff, -1.f, 1.f) : 0.f;
    if (!std::isfinite(e.x.portaFrom) || e.x.portaFrames <= 0) e.x.porta = false;
  }
  e.offset = std::max(0, offset);
  e.key = std::clamp(pitch, 0, 127);
  e.pitch = e.key + e.x.fine;
  e.vel = std::isfinite(velocity) ? std::clamp(velocity, 0.f, 1.f) : 0.f;
  e.x.velocity = extra && std::isfinite(extra->velocity) ? std::clamp(extra->velocity, 0.f, 1.f) : e.vel;
  e.len = std::max<int64_t>(1, lengthFrames);
  e.volMul = std::isfinite(volMul) ? std::max(0.f, volMul) : 1.f;
  e.panOff = std::isfinite(panOff) ? std::clamp(panOff, -1.f, 1.f) : 0.f;
  push(e);
}

void InstrumentBase::noteOff(uint32_t tag) {
  if (tag == 0) return;
  for (int i = 0; i < nEvents_; ++i)  // not started yet
    if (Event& e = events_[static_cast<size_t>(i)]; !e.slide && e.x.tag == tag) e.len = 1;
  endNote(tag);
}

void InstrumentBase::slide(int offset, double pitch, int color, int64_t frames) {
  if (!std::isfinite(pitch)) return;
  Event e;
  e.slide = true;
  e.offset = std::max(0, offset);
  e.pitch = std::clamp(pitch, 0.0, 128.0);
  e.x.color = color;
  e.len = std::max<int64_t>(1, frames);
  push(e);
}

void InstrumentBase::releaseAll() {
  releaseVoices();
  nEvents_ = 0;
}

void InstrumentBase::resetVoices() {
  clearVoices();
  nEvents_ = 0;
  tickPos_ = 0;
  sm_ = target_;
  smoothing_ = false;
  mix_ = -1.f;
  dying_ = -1;
  out_ = Route{};
}

void InstrumentBase::fadeOutAll() {
  if (dying_ < 0) dying_ = fadeFrames_;
}

void InstrumentBase::automateParam(int index, float v) {
  if (index < 0 || index >= paramCount() || !(v >= 0.f && v <= 1.f)) return;
  target_[static_cast<size_t>(index)] = sm_[static_cast<size_t>(index)] = v;
}

void InstrumentBase::releaseAutomation() {
  if (target_ == knob_) return;
  target_ = knob_;  // same size: no allocation
  smoothing_ = true;
}

void InstrumentBase::drainParams() {
  ParamMsg m;
  while (q_.pop(m)) {
    target_[static_cast<size_t>(m.index)] = knob_[static_cast<size_t>(m.index)] = m.value;
    smoothing_ = true;
  }
}

void InstrumentBase::beginExport() {
  drainParams();
  flushParams();  // what a full queue had left behind
  drainParams();
  live_ = target_;
  liveKnob_ = target_ = knob_;
  exporting_ = true;
  beginExportHook();
}

void InstrumentBase::endExport() {
  if (!exporting_) return;  // added during the export
  // Knobs moved during the export still wait in the queue and win when drained.
  target_ = live_;
  exporting_ = false;
}

void InstrumentBase::smoothTick() {
  if (!smoothing_) return;
  smoothing_ = false;
  for (size_t i = 0; i < sm_.size(); ++i) {
    const float d = target_[i] - sm_[i];
    if (std::fabs(d) < 1e-5f) {
      sm_[i] = target_[i];
    } else {
      sm_[i] += d * smoothA_;
      smoothing_ = true;
    }
  }
}

void InstrumentBase::panGains(double volume, double pan, float& l, float& r) {
  constexpr double kPi = 3.14159265358979323846;
  const double a = (std::clamp(pan, -1.0, 1.0) + 1.0) * kPi / 4.0;
  const double k = volume * std::sqrt(2.0);
  l = static_cast<float>(k * std::cos(a));
  r = static_cast<float>(k * std::sin(a));
}

void InstrumentBase::mix(Route& r, const float* l, const float* rr, int at, int n) {
  float* outL = busL_[r.bus] + done_ + at;
  float* outR = busR_[r.bus] + done_ + at;
  const float* gain = gain_.data() + at;
  int f = 0;
  if (r.xfade > 0) {
    float* oldL = busL_[r.prev] + done_ + at;
    float* oldR = busR_[r.prev] + done_ + at;
    for (; f < n && r.xfade > 0; ++f, --r.xfade) {
      const float w = static_cast<float>(r.xfade) / static_cast<float>(fadeFrames_ + 1);
      oldL[f] += w * gain[f] * l[f];
      oldR[f] += w * gain[f] * rr[f];
      outL[f] += (1.f - w) * gain[f] * l[f];
      outR[f] += (1.f - w) * gain[f] * rr[f];
    }
  }
  for (; f < n; ++f) {
    outL[f] += gain[f] * l[f];
    outR[f] += gain[f] * rr[f];
  }
}

void InstrumentBase::finishChunk(int n) { mix(out_, bufL_.data(), bufR_.data(), 0, n); }

int InstrumentBase::rampSpan(int at) {
  constexpr int kStep = 8;  // from where the ramp began, whatever the blocks
  const int left = ramping_ ? ctx_.rampLeft - done_ - at : 0;
  if (left <= 0) {
    ctx_.volume = volume_;
    ctx_.pan = pan_;
    return 0;
  }
  const int into = (ctx_.rampTotal - left) % kStep;
  const float w = static_cast<float>(left + into) / static_cast<float>(ctx_.rampTotal);
  ctx_.volume = volume_ + (ctx_.rampVolume - volume_) * w;
  ctx_.pan = pan_ + (ctx_.rampPan - pan_) * w;
  return std::min(left, kStep - into);
}

void InstrumentBase::renderChunk(int n) {
  int next = 0;
  for (int pos = 0; pos < n;) {
    pos_ = pos;
    if (tickPos_ == 0) smoothTick();
    // Note-ons first: a note starting with a slide glides too.
    const int first = next;
    bool anySlide = false;
    for (; next < nEvents_ && events_[static_cast<size_t>(next)].offset <= pos; ++next) {
      const Event& e = events_[static_cast<size_t>(next)];
      if (e.slide) anySlide = true;
      else startNote(e);
    }
    if (anySlide)
      for (int i = first; i < next; ++i)
        if (events_[static_cast<size_t>(i)].slide) startSlide(events_[static_cast<size_t>(i)]);
    int end = std::min(n, pos + kTick - tickPos_);
    if (next < nEvents_) end = std::min(end, events_[static_cast<size_t>(next)].offset);
    if (const int most = rampSpan(pos)) end = std::min(end, pos + most);
    renderSpan(pos, end - pos);
    tickPos_ = (tickPos_ + end - pos) % kTick;
    pos = end;
  }
  // Events beyond this chunk carry over.
  for (int i = next; i < nEvents_; ++i) {
    events_[static_cast<size_t>(i - next)] = events_[static_cast<size_t>(i)];
    events_[static_cast<size_t>(i - next)].offset -= n;
  }
  nEvents_ -= next;
}

bool InstrumentBase::render(float* const* busL, float* const* busR, int buses, int n, const RenderContext& ctx) {
  if (!exporting_) drainParams();  // an export keeps the values it began with
  if (smoothing_ && !sounding()) {  // nothing to glide: the next note starts at the knobs
    sm_ = target_;
    smoothing_ = false;
  }
  const RenderContext before = ctx_;
  ctx_ = ctx;
  if (dying_ >= 0) {  // removed: fades from the level it had
    ctx_.volume = before.volume;
    ctx_.pan = before.pan;
  }
  if (!std::isfinite(ctx_.volume)) ctx_.volume = 0.f;
  if (!std::isfinite(ctx_.pan)) ctx_.pan = 0.f;
  volume_ = ctx_.volume;
  pan_ = ctx_.pan;
  if (ctx.rampLeft == ctx.rampTotal) ramping_ = sounding();
  else if (ctx.rampLeft <= 0) ramping_ = false;
  busL_ = busL;
  busR_ = busR;
  buses_ = std::max(1, buses);
  ctx_.insert = std::clamp(ctx_.insert, 0, buses_ - 1);
  out_.to(ctx_.insert, fadeFrames_);
  float mixTarget = ctx.audible ? 1.f : 0.f;
  if (mix_ < 0.f) mix_ = mixTarget;
  if (dying_ >= 0) mixTarget = std::min(mixTarget, mix_);  // a muted one stays silent
  beginBlock();
  if (!sounding() && nEvents_ == 0 && mix_ == mixTarget && out_.xfade == 0 && !smoothing_ && dying_ < 0) {
    tickPos_ = (tickPos_ + n) % kTick;  // idle: only the clocks run
    endBlock(n);
    return false;
  }
  const float step = 1.f / static_cast<float>(fadeFrames_);
  for (done_ = 0; done_ < n;) {
    const int c = std::min(kMaxBlock, n - done_);
    for (int f = 0; f < c; ++f) {
      if (mix_ < mixTarget) mix_ = std::min(mixTarget, mix_ + step);
      else if (mix_ > mixTarget) mix_ = std::max(mixTarget, mix_ - step);
      float g = mix_;
      if (dying_ >= 0) {
        g *= static_cast<float>(dying_) * step;
        dying_ = std::max(0, dying_ - 1);
      }
      gain_[static_cast<size_t>(f)] = g;
    }
    std::memset(bufL_.data(), 0, sizeof(float) * static_cast<size_t>(c));
    std::memset(bufR_.data(), 0, sizeof(float) * static_cast<size_t>(c));
    renderChunk(c);
    finishChunk(c);
    done_ += c;
  }
  endBlock(n);
  if (dying_ == 0) clearVoices();  // faded out: nothing left to play
  return dying_ != 0 && (sounding() || nEvents_ > 0);
}

}  // namespace musian
