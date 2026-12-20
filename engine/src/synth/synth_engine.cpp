#include "synth/synth_engine.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace musian::synth {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr float kSqrt2 = 1.41421356f;
constexpr float kSilent = 1e-4f;  // osc level below this is skipped
}  // namespace

SynthEngine::SynthEngine(int sampleRate)
    : sr_(std::max(1, sampleRate)),
      fadeFrames_(std::max(1, sr_ / 100)),
      smoothA_(static_cast<float>(1.0 - std::exp(-static_cast<double>(kTick) / (0.01 * sr_)))),
      bufL_(kMaxBlock),
      bufR_(kMaxBlock) {
  (void)sineTable();  // build the table here, not on the audio thread
  for (int i = 0; i < kParamCount; ++i) ctl_[static_cast<size_t>(i)] = target_[static_cast<size_t>(i)] =
      sm_[static_cast<size_t>(i)] = kDefaults[i];
  uint32_t seed = 0x12345678u;
  for (Voice& v : voices_) {
    seed = seed * 1664525u + 1013904223u;
    v.rng[0] = seed | 1u;
    seed = seed * 1664525u + 1013904223u;
    v.rng[1] = seed | 1u;
  }
}

// ---------------------------------------------------------------- control

bool SynthEngine::setParam(int index, float v) {
  if (index < 0 || index >= kParamCount || !(v >= 0.f && v <= 1.f)) return false;
  ctl_[static_cast<size_t>(index)] = v;
  flushParams();
  // Never let an older retried value overtake this one: queue behind it.
  if (anyDirty_ || !q_.push({index, v})) {
    dirty_[static_cast<size_t>(index)] = true;
    anyDirty_ = true;
  }
  return true;
}

float SynthEngine::param(int index) const {
  return (index >= 0 && index < kParamCount) ? ctl_[static_cast<size_t>(index)] : 0.f;
}

void SynthEngine::flushParams() {
  if (!anyDirty_) return;
  for (int i = 0; i < kParamCount; ++i) {
    if (!dirty_[static_cast<size_t>(i)]) continue;
    if (!q_.push({i, ctl_[static_cast<size_t>(i)]})) return;
    dirty_[static_cast<size_t>(i)] = false;
  }
  anyDirty_ = false;
}

// ---------------------------------------------------------------- audio

void SynthEngine::noteOn(int offset, int pitch, float velocity, int64_t lengthFrames, float volMul, float panOff) {
  if (nEvents_ >= kMaxEvents) return;
  Event& e = events_[static_cast<size_t>(nEvents_++)];
  e.offset = std::max(0, offset);
  e.pitch = std::clamp(pitch, 0, 127);
  e.vel = std::isfinite(velocity) ? std::clamp(velocity, 0.f, 1.f) : 0.f;
  e.len = std::max<int64_t>(1, lengthFrames);
  e.volMul = std::isfinite(volMul) ? std::max(0.f, volMul) : 1.f;
  e.panOff = std::isfinite(panOff) ? std::clamp(panOff, -1.f, 1.f) : 0.f;
}

void SynthEngine::releaseAll() {
  releaseSounding();
  nEvents_ = 0;
}

void SynthEngine::releaseSounding() {
  for (Voice& v : voices_)
    if (v.on && !v.stolen) {
      v.amp.gateOff();
      v.filt.gateOff();
      v.left = 0;
    }
  nHeld_ = 0;
}

void SynthEngine::resetVoices() {
  uint32_t seed = 0x12345678u;
  for (Voice& v : voices_) {
    v = Voice{};
    seed = seed * 1664525u + 1013904223u;
    v.rng[0] = seed | 1u;
    seed = seed * 1664525u + 1013904223u;
    v.rng[1] = seed | 1u;
  }
  nEvents_ = 0;
  nHeld_ = 0;
  monoVoice_ = -1;
  counter_ = 0;
  tickPos_ = 0;
  lfo_ = Lfo{};
  lfoVal_ = 0.f;
  sm_ = target_;
  mix_ = -1.f;
  bus_ = -1;
  prevBus_ = 0;
  xfade_ = 0;
}

void SynthEngine::fadeOutAll() {
  for (Voice& v : voices_)
    if (v.on && !v.stolen) {
      v.stolen = true;
      v.fade = fadeFrames_;
    }
  nHeld_ = 0;
  nEvents_ = 0;
  monoVoice_ = -1;
}

int SynthEngine::activeVoices() const {
  int c = 0;
  for (const Voice& v : voices_) c += (v.on && !v.stolen) ? 1 : 0;
  return c;
}

int SynthEngine::fadingVoices() const {
  int c = 0;
  for (const Voice& v : voices_) c += (v.on && v.stolen) ? 1 : 0;
  return c;
}

void SynthEngine::automateParam(int index, float v) {
  if (index < 0 || index >= kParamCount || !(v >= 0.f && v <= 1.f)) return;
  target_[static_cast<size_t>(index)] = sm_[static_cast<size_t>(index)] = v;
}

void SynthEngine::drainParams() {
  ParamMsg m;
  while (q_.pop(m)) target_[static_cast<size_t>(m.index)] = m.value;
  const bool mono = toggle(target_[kMono]);
  if (mono != mono_) {  // switching modes: release what sounds, keep pending note-ons
    releaseSounding();
    monoVoice_ = -1;
    mono_ = mono;
  }
}

SynthEngine::Voice& SynthEngine::allocVoice() {
  Voice* oldest = nullptr;
  Voice* freeSlot = nullptr;
  int active = 0;
  for (Voice& v : voices_) {
    if (!v.on) {
      if (!freeSlot) freeSlot = &v;
      continue;
    }
    if (v.stolen) continue;
    ++active;
    if (!oldest || v.age < oldest->age) oldest = &v;
  }
  if (active >= kPolyphony && oldest) {
    oldest->stolen = true;
    oldest->fade = fadeFrames_;
    if (monoVoice_ == static_cast<int>(oldest - voices_.data())) monoVoice_ = -1;
  }
  if (!freeSlot)  // every slot busy with fading voices: hard-cut the oldest
    for (Voice& v : voices_)
      if (v.stolen && (!freeSlot || v.age < freeSlot->age)) freeSlot = &v;
  return *freeSlot;  // kSlots > kPolyphony, so one always exists
}

void SynthEngine::initVoice(Voice& v, int pitch, float vel, int64_t len) {
  bool anyOn = false;
  for (const Voice& o : voices_) anyOn = anyOn || (o.on && !o.stolen);
  if (!anyOn) lfo_.phase = 0;  // the first note retriggers the LFO
  v.on = true;
  v.stolen = false;
  v.fade = 0;
  v.age = ++counter_;
  v.left = len;
  v.elapsed = 0;
  v.vel = vel;
  v.cur = v.target = pitch;
  v.glideStep = 0;
  for (auto& o : v.osc) o[0] = o[1] = OscState{};
  v.amp.reset();
  v.filt.reset();
  v.svf[0].reset();
  v.svf[1].reset();
  voiceControl(v);  // stage times, pitch, gains before the first sample
  v.amp.gateOn();
  v.filt.gateOn();
}

void SynthEngine::glideTo(Voice& v, int pitch) {
  v.target = pitch;
  const double frames = timeSec(sm_[kGlide], kGlideMaxSec) * sr_;
  if (frames < 1.0) {
    v.cur = pitch;
    v.glideStep = 0;
  } else {
    v.glideStep = (v.target - v.cur) / frames;
  }
}

void SynthEngine::startNote(const Event& e) {
  if (!mono_) {
    Voice& v = allocVoice();
    v.volMul = e.volMul;
    v.panOff = e.panOff;
    initVoice(v, e.pitch, e.vel, e.len);
    return;
  }
  if (nHeld_ >= kMaxHeld) {  // drop the oldest held note
    std::memmove(held_.data(), held_.data() + 1, sizeof(Held) * (kMaxHeld - 1));
    --nHeld_;
  }
  held_[static_cast<size_t>(nHeld_++)] = {e.pitch, e.vel, e.len};
  Voice* m = monoVoice_ >= 0 ? &voices_[static_cast<size_t>(monoVoice_)] : nullptr;
  if (m && (!m->on || m->stolen)) m = nullptr;
  if (m) {
    m->volMul = e.volMul;
    m->panOff = e.panOff;
  }
  if (m && !m->amp.releasing()) {
    glideTo(*m, e.pitch);  // legato: glide, no retrigger
  } else if (m) {
    m->cur = m->target = e.pitch;  // re-attack from the current level
    m->glideStep = 0;
    m->vel = e.vel;
    m->amp.gateOn();
    m->filt.gateOn();
  } else {
    Voice& v = allocVoice();
    v.volMul = e.volMul;
    v.panOff = e.panOff;
    initVoice(v, e.pitch, e.vel, 0);  // the held stack sends the note-off
    monoVoice_ = static_cast<int>(&v - voices_.data());
  }
}

void SynthEngine::voiceControl(Voice& v) {
  const auto& t = target_;
  const auto& s = sm_;
  const float sr = static_cast<float>(sr_);
  const float ms1 = sr / 1000.f;  // minimum 1 ms ramps (no clicks)
  auto frames = [&](int p, double maxSec) { return static_cast<float>(timeSec(s[static_cast<size_t>(p)], maxSec) * sr_); };
  v.amp.setStages(frames(kAmpDelay, kShortMaxSec), std::max(ms1, frames(kAmpAttack, kEnvMaxSec)),
                  frames(kAmpHold, kShortMaxSec), std::max(ms1, frames(kAmpDecay, kEnvMaxSec)), s[kAmpSustain],
                  std::max(ms1, frames(kAmpRelease, kEnvMaxSec)));
  v.filt.setStages(0, std::max(ms1, frames(kFilterAttack, kEnvMaxSec)), 0,
                   std::max(ms1, frames(kFilterDecay, kEnvMaxSec)), s[kFilterSustain],
                   std::max(ms1, frames(kFilterRelease, kEnvMaxSec)));

  // Glide (constant time: reaches the target in the glide time).
  if (v.glideStep != 0.0) {
    v.cur += v.glideStep * kTick;
    if ((v.glideStep > 0 && v.cur >= v.target) || (v.glideStep < 0 && v.cur <= v.target)) {
      v.cur = v.target;
      v.glideStep = 0;
    }
  }

  // LFO with its delay as a fade-in from the note onset.
  const double delay = timeSec(s[kLfoDelay], kShortMaxSec) * sr_;
  const float ramp = delay >= 1.0 ? static_cast<float>(std::min(1.0, static_cast<double>(v.elapsed) / delay)) : 1.f;
  const float amt = s[kLfoAmount] * ramp;
  const int tgt = choice(t[kLfoTarget], kTargetCount);
  const float lfo = lfoVal_ * amt;

  const double semis = v.cur + pitchOffset_ + (tgt == kTargetPitch ? 2.0 * lfo : 0.0);
  for (int o = 0; o < 3; ++o) {
    const size_t b = static_cast<size_t>(o * kOscStride);
    const double base = semis + coarseSemis(t[b + 2]) + fineCents(s[b + 3]) / 100.0 - 69.0;
    const double det = detuneCents(s[b + 4]) / 100.0;
    v.det[o] = det > 1e-4;
    v.dtL[o] = std::min(0.45, 440.0 * std::exp2((base - det * 0.5) / 12.0) / sr_);
    v.dtR[o] = v.det[o] ? std::min(0.45, 440.0 * std::exp2((base + det * 0.5) / 12.0) / sr_) : v.dtL[o];
    const float level = s[b + 1];
    const double a = (bipolar(s[b + 5]) + 1.0) * kPi / 4.0;
    v.gl[o] = level < kSilent ? 0.f : level * kSqrt2 * static_cast<float>(std::cos(a));
    v.gr[o] = level < kSilent ? 0.f : level * kSqrt2 * static_cast<float>(std::sin(a));
  }

  double oct = s[kFilterKeyTrack] * (v.cur - 60.0) / 12.0 + bipolar(s[kFilterEnvAmt]) * 6.0 * v.filt.level();
  if (tgt == kTargetCutoff) oct += 4.0 * lfo;
  const float hz = static_cast<float>(cutoffHz(s[kFilterCutoff]) * std::exp2(std::clamp(oct, -12.0, 12.0)));
  v.svf[0].set(hz, static_cast<float>(resonanceQ(s[kFilterRes])), sr_);
  const float ic1 = v.svf[1].ic1, ic2 = v.svf[1].ic2;
  v.svf[1] = v.svf[0];
  v.svf[1].ic1 = ic1;
  v.svf[1].ic2 = ic2;

  const float velGain = 1.f - s[kVelSens] * (1.f - v.vel);
  const float lfoGain = tgt == kTargetVolume ? 1.f - 0.5f * amt * (1.f - lfoVal_) : 1.f;
  v.gain = 0.5f * velGain * lfoGain;
  if (v.volMul != 1.f) v.gain *= v.volMul;
  if (tgt == kTargetPan || v.panOff != 0.f) {
    const double lp = tgt == kTargetPan ? static_cast<double>(lfo) : 0.0;
    const double a = (std::clamp(lp + static_cast<double>(v.panOff), -1.0, 1.0) + 1.0) * kPi / 4.0;
    v.panL = kSqrt2 * static_cast<float>(std::cos(a));
    v.panR = kSqrt2 * static_cast<float>(std::sin(a));
  } else {
    v.panL = v.panR = 1.f;
  }
}

void SynthEngine::controlTick(double fpb) {
  for (int i = 0; i < kParamCount; ++i)
    sm_[static_cast<size_t>(i)] += (target_[static_cast<size_t>(i)] - sm_[static_cast<size_t>(i)]) * smoothA_;
  lfoVal_ = lfo_.value(choice(target_[kLfoShape], kLfoShapeCount));
  lfo_.advance(lfoRateHz(toggle(target_[kLfoTempo]), sm_[kLfoRate], choice(target_[kLfoSync], kSyncCount), fpb, sr_),
               kTick, sr_);
  for (Voice& v : voices_)
    if (v.on) voiceControl(v);
}

void SynthEngine::renderChunk(int n, double fpb) {
  float* L = bufL_.data();
  float* R = bufR_.data();
  std::memset(L, 0, sizeof(float) * static_cast<size_t>(n));
  std::memset(R, 0, sizeof(float) * static_cast<size_t>(n));
  int waves[3];
  for (int o = 0; o < 3; ++o) waves[o] = choice(target_[static_cast<size_t>(o * kOscStride)], kWaveCount);
  const int ftype = choice(target_[kFilterType], kFilterTypeCount);

  for (int f = 0; f < n; ++f) {
    if (tickPos_ == 0) {
      controlTick(fpb);
      for (int o = 0; o < 3; ++o) waves[o] = choice(target_[static_cast<size_t>(o * kOscStride)], kWaveCount);
    }
    tickPos_ = (tickPos_ + 1) % kTick;

    for (int i = 0; i < nEvents_; ++i)
      if (events_[static_cast<size_t>(i)].offset == f) startNote(events_[static_cast<size_t>(i)]);

    if (mono_ && nHeld_ > 0) {  // held-note countdown: note-off / glide back
      for (int i = 0; i < nHeld_;) {
        Held& h = held_[static_cast<size_t>(i)];
        if (--h.left > 0) {
          ++i;
          continue;
        }
        const bool top = i == nHeld_ - 1;
        std::memmove(held_.data() + i, held_.data() + i + 1, sizeof(Held) * static_cast<size_t>(nHeld_ - i - 1));
        --nHeld_;
        if (!top || monoVoice_ < 0) continue;
        Voice& m = voices_[static_cast<size_t>(monoVoice_)];
        if (nHeld_ > 0) {
          glideTo(m, held_[static_cast<size_t>(nHeld_ - 1)].pitch);
        } else {
          m.amp.gateOff();
          m.filt.gateOff();
        }
      }
    }

    for (Voice& v : voices_) {
      if (!v.on) continue;
      ++v.elapsed;
      if (v.left > 0 && --v.left == 0) {
        v.amp.gateOff();
        v.filt.gateOff();
      }
      const float env = v.amp.next();
      v.filt.next();
      if (v.amp.idle()) {
        v.on = false;
        continue;
      }
      float l = 0.f, r = 0.f;
      for (int o = 0; o < 3; ++o) {
        if (v.gl[o] == 0.f && v.gr[o] == 0.f) continue;
        const float sl = oscStep(waves[o], v.osc[o][0], v.dtL[o], v.rng[0]);
        float sr = sl;
        if (v.det[o]) sr = oscStep(waves[o], v.osc[o][1], v.dtR[o], v.rng[1]);
        else v.osc[o][1] = v.osc[o][0];
        l += sl * v.gl[o];
        r += sr * v.gr[o];
      }
      l = v.svf[0].process(l, ftype);
      r = v.svf[1].process(r, ftype);
      float g = env * v.gain;
      if (v.stolen) {
        if (v.fade <= 0) {
          v.on = false;
          continue;
        }
        g *= static_cast<float>(v.fade) / static_cast<float>(fadeFrames_ + 1);
        if (--v.fade <= 0) v.on = false;
      }
      L[f] += l * g * v.panL;
      R[f] += r * g * v.panR;
    }
  }
  // Events not reached yet (offset beyond this chunk) carry over.
  int k = 0;
  for (int i = 0; i < nEvents_; ++i) {
    Event e = events_[static_cast<size_t>(i)];
    if (e.offset < n) continue;
    e.offset -= n;
    events_[static_cast<size_t>(k++)] = e;
  }
  nEvents_ = k;
  if (monoVoice_ >= 0 && !voices_[static_cast<size_t>(monoVoice_)].on) monoVoice_ = -1;
}

bool SynthEngine::render(float* const* busL, float* const* busR, int buses, int insert, float volume, float pan,
                         bool audible, int n, double fpb) {
  drainParams();
  buses = std::max(1, buses);
  const double p = std::isfinite(pan) ? std::clamp(static_cast<double>(pan), -1.0, 1.0) : 0.0;
  const double a = (p + 1.0) * kPi / 4.0;
  const double k = (std::isfinite(volume) ? static_cast<double>(volume) : 0.0) * std::sqrt(2.0);
  const float gL = static_cast<float>(k * std::cos(a));
  const float gR = static_cast<float>(k * std::sin(a));
  const float mixTarget = audible ? 1.f : 0.f;
  if (mix_ < 0.f) mix_ = mixTarget;
  const float step = 1.f / static_cast<float>(fadeFrames_);
  const int toBus = std::clamp(insert, 0, buses - 1);
  if (bus_ < 0) {
    bus_ = toBus;
  } else if (toBus != bus_) {
    prevBus_ = bus_;
    bus_ = toBus;
    xfade_ = fadeFrames_;
  }
  for (int done = 0; done < n;) {
    const int c = std::min(kMaxBlock, n - done);
    renderChunk(c, fpb);
    float* outL = busL[bus_] + done;
    float* outR = busR[bus_] + done;
    float* oldL = busL[prevBus_] + done;
    float* oldR = busR[prevBus_] + done;
    for (int f = 0; f < c; ++f) {
      if (mix_ < mixTarget) mix_ = std::min(mixTarget, mix_ + step);
      else if (mix_ > mixTarget) mix_ = std::max(mixTarget, mix_ - step);
      float g = mix_;
      if (xfade_ > 0) {
        const float w = static_cast<float>(xfade_) / static_cast<float>(fadeFrames_ + 1);
        --xfade_;
        oldL[f] += w * g * gL * bufL_[static_cast<size_t>(f)];
        oldR[f] += w * g * gR * bufR_[static_cast<size_t>(f)];
        g *= 1.f - w;
      }
      outL[f] += g * gL * bufL_[static_cast<size_t>(f)];
      outR[f] += g * gR * bufR_[static_cast<size_t>(f)];
    }
    done += c;
  }
  for (const Voice& v : voices_)
    if (v.on) return true;
  return nEvents_ > 0;
}

void SynthEngine::renderTo(float* L, float* R, int n, double fpb) {
  float* const bl[1] = {L};
  float* const br[1] = {R};
  render(bl, br, 1, 0, 1.f, 0.f, true, n, fpb);
}

}  // namespace musian::synth
