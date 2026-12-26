#include "instruments/tri_osc.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr float kVoiceGain = 0.5f;
constexpr double kAmLimit = 0.23;  // both factors under a quarter of the rate: no product aliases

uint32_t scramble(uint32_t x) {
  x += 0x9E3779B9u;
  x = (x ^ (x >> 16)) * 0x85EBCA6Bu;
  x = (x ^ (x >> 13)) * 0xC2B2AE35u;
  return x ^ (x >> 16);
}
double wrap(double p) { return p - std::floor(p); }
int waveOf(float v) { return std::clamp(static_cast<int>(std::lround(v * 5.f)), 0, triosc::kWaveCount - 1); }
constexpr InsParams kNoIns{};
const InsParams& insOf(const Instrument::RenderContext& c) { return c.ins ? *c.ins : kNoIns; }
}  // namespace

TriOsc::TriOsc(int sampleRate) : InstrumentBase(sampleRate, triosc::kDefaults), tables_(waveTables()) {}

void TriOsc::fadeVoice(Voice& v, int frames) {
  v.fadeStep = std::max(v.fadeStep, v.fade / static_cast<float>(frames + 1));
}

void TriOsc::beginBlock() {
  if (ctx().playing && !wasPlaying_) noteCount_ = 0;  // every Play draws the same phases
  wasPlaying_ = ctx().playing;
  for (size_t i = 0; i < voices_.size(); ++i)
    if (voices_[i].on) prepare(i);
}

void TriOsc::endBlock(int n) {
  if (ctx().playing) insAdvanceGlobal(insOf(ctx()), globalLfo_, n, ctx().framesPerBeat, sr_);
}

void TriOsc::prepare(size_t i) {
  const Voice& v = voices_[i];
  const InsParams& ip = insOf(ctx());
  const float x = (ctx().modX >= 0.f ? ctx().modX : ip.modX) + ctx().levelModX + v.modX;
  const float y = (ctx().modY >= 0.f ? ctx().modY : ip.modY) + ctx().levelModY + v.modY;
  ins_[i].panLaw = ctx().panLaw;
  ins_[i].setup(ip, v.ins, std::clamp(x, 0.f, 1.f), std::clamp(y, 0.f, 1.f), ctx().framesPerBeat, sr_, v.relMul,
                fadeFrames_);
}

void TriOsc::startNote(const Event& e) {
  Voice* free = nullptr;
  Voice* oldest = nullptr;  // still playing
  Voice* fading = nullptr;  // oldest of the ones fading
  int active = 0;
  for (Voice& v : voices_) {
    if (!v.on) {
      if (!free) free = &v;
    } else if (v.fadeStep > 0.f) {
      if (!fading || v.age < fading->age) fading = &v;
    } else {
      ++active;
      if (!oldest || v.age < oldest->age) oldest = &v;
    }
  }
  if (active >= kPolyphony) fadeVoice(*oldest, fadeFrames_);
  Voice& v = free ? *free : *fading;  // kSlots > kPolyphony: one of them exists
  v = Voice{};
  v.on = true;
  v.age = ++counter_;
  v.left = e.len;
  v.tag = e.x.tag;
  v.target = e.pitch;
  v.cur = e.x.porta ? e.x.portaFrom : e.pitch;
  if (e.x.porta) v.glideStep = (v.target - v.cur) / e.x.portaFrames;
  v.color = e.x.color;
  v.gain = kVoiceGain * e.vel * e.volMul;
  v.panOff = e.panOff;
  v.relMul = e.x.releaseMul;
  v.modX = e.x.cutoffOff;
  v.modY = e.x.resOff;
  ++noteCount_;
  for (uint32_t o = 0; o < 3; ++o) {
    const uint32_t r = scramble(noteCount_ * 3 + o);
    v.osc[o].random = static_cast<double>(r) / 4294967296.0 * t(triosc::kRandomPhase);
    v.osc[o].rng = r | 1u;
  }
  prepare(static_cast<size_t>(&v - voices_.data()));
}

void TriOsc::startSlide(const Event& e) {
  for (Voice& v : voices_) {
    if (!v.on || v.fadeStep > 0.f || v.left == 0 || v.color != e.x.color) continue;
    v.target = e.pitch;
    v.glideStep = (v.target - v.cur) / static_cast<double>(e.len);
  }
}

void TriOsc::endNote(uint32_t tag) {
  for (Voice& v : voices_)
    if (v.on && v.tag == tag && v.left > 0) v.left = 1;
}

void TriOsc::releaseVoices() {
  for (Voice& v : voices_)
    if (v.on) fadeVoice(v, fadeFrames_);
}

void TriOsc::clearVoices() {
  for (Voice& v : voices_) v.on = false;
  counter_ = 0;
  noteCount_ = 0;
  globalLfo_.fill(0.0);
}

bool TriOsc::sounding() const {
  return std::any_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; });
}

// Like the sampler: a note still playing holds the export's tail, however
// silent its envelope is now.
bool TriOsc::rising() const {
  return std::any_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on && v.gain > 0.f; });
}

void TriOsc::control(Voice& v, double pitchFactor) {
  using namespace triosc;
  if (v.glideStep != 0.0 && v.frame > 0) {
    v.cur += v.glideStep * kTick;
    if ((v.glideStep > 0) == (v.cur >= v.target)) {
      v.cur = v.target;
      v.glideStep = 0.0;
    }
  }
  const double limit = t(kAm) >= 0.5f ? kAmLimit : 0.46;
  for (int o = 0; o < 3; ++o) {
    Osc& osc = v.osc[static_cast<size_t>(o)];
    const int b = o * kStride;
    const int wave = waveOf(t(b + kWave));
    const double semis = v.cur + pitchOffset() + std::round(t(b + kCoarse) * 48.0 - 24.0) + (s(b + kFine) * 2.0 - 1.0);
    const double detune = s(b + kDetune) * 2.0 - 1.0;  // semitones from left to right
    const double apart = s(b + kStereoPhase);
    osc.noise = wave == kNoiseWave;
    osc.stereo = !osc.noise && (detune != 0.0 || apart != 0.0 || osc.run[0] != osc.run[1]);
    for (int c = 0; c < 2; ++c) {
      const double side = c ? 0.5 : -0.5;
      osc.dt[c] = c && detune == 0.0 ? osc.dt[0] : 440.0 * std::exp2((semis + side * detune - 69.0) / 12.0) / sr_;
      osc.off[c] = s(b + kPhase) + osc.random + (c ? apart : 0.0);
      if (!osc.noise) osc.pick[c] = tables_.pick(wave, osc.dt[c] * pitchFactor, limit);
    }
    const float level = s(b + kVolume) * (t(b + kInvert) >= 0.5f ? -1.f : 1.f);
    panGains(level, s(b + kPan) * 2.0 - 1.0, osc.gl, osc.gr);
  }
}

void TriOsc::renderSpan(int at, int n) {
  using namespace triosc;
  const bool am = t(kAm) >= 0.5f;
  const float depth = s(2 * kStride + kVolume);
  const float third = t(2 * kStride + kInvert) >= 0.5f ? -depth : depth;
  float* L = bufL_.data() + at;
  float* R = bufR_.data() + at;
  const double k = static_cast<double>(ctx().volume) * std::sqrt(2.0);
  for (size_t i = 0; i < voices_.size(); ++i) {
    Voice& v = voices_[i];
    if (!v.on) continue;
    const InsBlock& ib = ins_[i];
    const double pan = std::clamp(static_cast<double>(ctx().pan) + v.panOff, -1.0, 1.0);
    float gL, gR;
    panGains(ctx().volume, pan, gL, gR, ctx().panLaw);
    for (int f = 0; f < n; ++f) {
      const bool released = v.left == 0;
      if (v.left > 0 && --v.left == 0 && ib.any) v.ins.noteOff();
      if (v.left == 0 && v.fadeStep == 0.f && !(ib.any && ib.envOn[InsParams::kVolume])) {
        // The envelope that ended this note was switched off: from its level.
        if (released) v.fade *= v.ins.env[InsParams::kVolume].level;
        if (v.fade <= 0.f) {
          v.on = false;
          break;
        }
        fadeVoice(v, fadeFrames_);
      }
      float g = v.gain, cL = gL, cR = gR, tx = 0.f, ty = 0.f;
      double oct = 0.0;
      if (v.fadeStep > 0.f) {
        v.fade -= v.fadeStep;
        if (v.fade <= 0.f) {
          v.on = false;
          break;
        }
        g *= v.fade;
      }
      if (ib.any) {
        if (!v.ins.lfoInit) ib.onset(v.ins, blockFrame() + f, globalLfo_.data());
        if (!ib.step(v.ins, pan, k, g, cL, cR, oct, tx, ty)) {  // release finished
          v.on = false;
          break;
        }
      }
      const double factor = oct != 0.0 ? std::exp2(oct) : 1.0;
      if (v.frame % kTick == 0) control(v, factor);

      float yl[3], yr[3];
      for (size_t o = 0; o < 3; ++o) {
        Osc& osc = v.osc[o];
        if (osc.noise) {
          osc.rng ^= osc.rng << 13;
          osc.rng ^= osc.rng >> 17;
          osc.rng ^= osc.rng << 5;
          yl[o] = yr[o] = static_cast<float>(static_cast<int32_t>(osc.rng)) * (1.f / 2147483648.f);
          continue;
        }
        if (osc.gl == 0.f && osc.gr == 0.f) {
          yl[o] = yr[o] = 0.f;
        } else {
          yl[o] = WaveTables::read(osc.pick[0], wrap(osc.run[0] + osc.off[0]));
          yr[o] = osc.stereo ? WaveTables::read(osc.pick[1], wrap(osc.run[1] + osc.off[1])) : yl[o];
        }
        osc.run[0] = wrap(osc.run[0] + osc.dt[0] * factor);
        osc.run[1] = osc.stereo ? wrap(osc.run[1] + osc.dt[1] * factor) : osc.run[0];
      }
      float l = yl[0] * v.osc[0].gl + yl[1] * v.osc[1].gl;
      float r = yr[0] * v.osc[0].gr + yr[1] * v.osc[1].gr;
      if (am) {
        l *= 1.f - depth + third * yl[2];
        r *= 1.f - depth + third * yr[2];
      } else {
        l += yl[2] * v.osc[2].gl;
        r += yr[2] * v.osc[2].gr;
      }
      if (ib.filter) ib.filterFrame(v.ins, v.frame > 0, tx, ty, l, r);
      L[f] += g * cL * l;
      R[f] += g * cR * r;
      ++v.frame;
    }
  }
}

}  // namespace musian
