#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>

#include "core/pan_law.h"
#include "synth/lfo.h"

// Per-frame code of a voice: inlined into its loop also where the compiler
// finds it too big (a call per frame costs the sampler about 15 %).
#if defined(_MSC_VER)
#define MUSIAN_ALWAYS_INLINE __forceinline
#else
#define MUSIAN_ALWAYS_INLINE inline __attribute__((always_inline))
#endif

namespace musian {

// INS tab (FL Channel settings > INS). Targets 0 pan, 1 volume, 2 Mod X
// (filter cutoff), 3 Mod Y (resonance), 4 pitch. Pan has no envelope. Times
// are normalised 0..1 (seconds = max * v^3, as the Musian Synth: delay/hold
// 2 s, attack/decay/release 10 s; with tempo sync the same number is beats).
struct InsEnvelope {
  bool on = false;
  float delay = 0.f, attack = 0.f, hold = 0.f, decay = 0.f, sustain = 1.f, release = 0.f;
  float attackTension = 0.f, decayTension = 0.f, releaseTension = 0.f;  // -1..1
  float amount = 0.f;  // -1..1 (ignored for volume; pitch: 1 = +12 semitones)
  bool tempo = false;
};
struct InsLfo {
  float amount = 0.f;  // -1..1, negative inverts the phase
  float speed = 0.5f;  // free: 0.05 * 400^v Hz; tempo: 8 * 128^-v bars
  float delay = 0.f, attack = 0.f;  // 0..1, seconds = 2 * v^3
  int shape = 0;                    // 0 sine, 1 triangle, 2 square
  bool tempo = false, global = false;
};
struct InsParams {
  static constexpr int kTargets = 5;
  enum Target { kPan = 0, kVolume, kModX, kModY, kPitch };
  std::array<InsEnvelope, kTargets> env{};
  std::array<InsLfo, kTargets> lfo{};
  float modX = 1.f, modY = 0.f;  // filter cutoff / resonance base 0..1
  int filterType = 0;  // 0 Fast LP, 1 LP, 2 BP, 3 HP, 4 Notch, 5 LP x2, 6 SVF LP, 7 SVF LP x2
};

// One running INS envelope (per voice).
struct InsEnvState {
  int stage = 0;  // 0 idle (off), 1 delay, 2 attack, 3 hold, 4 decay, 5 sustain, 6 release, 7 done
  double pos = 0.0;  // progress 0..1 inside the stage
  float level = 0.f, from = 0.f;
};

// INS modulation of one voice (retriggered at every note-on).
struct InsVoice {
  std::array<InsEnvState, InsParams::kTargets> env{};
  std::array<double, InsParams::kTargets> lfoPhase{};
  int64_t frames = 0;     // frames rendered with INS active since the onset
  bool lfoInit = false;
  bool filterOn = false;  // once active stays active for the voice (no jump)
  float fx = 0.f, fy = 0.f;  // smoothed Mod X / Mod Y
  int coefLeft = 0;
  struct Stage {
    float ic1 = 0.f, ic2 = 0.f;
  };
  Stage f1[2]{}, f2[2]{};
  float k = 2.f, a1 = 1.f, a2 = 0.f, a3 = 0.f;  // TPT SVF coefficients (both stages)

  void noteOff();  // running envelopes into their release
};

// Per-block INS constants of one voice, and its per-frame processing. Shared
// by the sampler and the instruments without modulation of their own. Audio
// thread; `ip` must outlive the block. The per-frame part is inline: no call
// through a pointer per sample.
class InsBlock {
 public:
  bool any = false;     // something to do: call onset() once, then step() per frame
  int panLaw = 0;       // PanLaw of step()'s pan
  bool filter = false;  // call filterFrame() per frame
  bool envOn[InsParams::kTargets]{};

  // baseX / baseY: Mod X / Mod Y with every offset applied, 0..1. relMul
  // scales the volume release, which never lasts less than outFrames.
  void setup(const InsParams& ip, const InsVoice& v, float baseX, float baseY, double framesPerBeat, int sampleRate,
             float relMul, int outFrames);
  // First active frame of the voice, `f` frames into the block. global: the
  // channel's running LFO phases at the block start (null = none yet).
  void onset(InsVoice& v, int f, const double* global) const;
  // Advances one frame: g takes the volume envelope / LFO, cL / cR the pan LFO
  // (pan -1..1, k = gain x sqrt 2), pitchOct octaves, tx / ty the filter
  // targets. false: the volume release finished, the voice ends.
  bool step(InsVoice& v, double pan, double k, float& g, float& cL, float& cR, double& pitchOct, float& tx,
            float& ty) const;
  // started: the voice already sounded unfiltered (the filter glides in from bypass).
  void filterFrame(InsVoice& v, bool started, float tx, float ty, float& l, float& r) const;

 private:
  static constexpr double kPi = 3.14159265358979323846;
  static void wrap(double& ph) { ph -= std::floor(ph); }
  // Tension: p^(2^(3t)); t = 0 is linear, any t is monotonic.
  static double warp(double p, float t) {
    return t == 0.f ? p : std::pow(p, std::exp2(3.0 * static_cast<double>(t)));
  }
  static void envStep(InsEnvState& e, const InsEnvelope& p, const double* inc);

  const InsParams* p_ = nullptr;
  int sr_ = 48000, type_ = 0;
  float smooth_ = 0.f;
  double envInc_[InsParams::kTargets][7]{};  // per stage 1..6: progress per frame (>= 1: instant)
  bool lfoOn_[InsParams::kTargets]{};
  double lfoInc_[InsParams::kTargets]{};
  double lfoD_[InsParams::kTargets]{}, lfoA_[InsParams::kTargets]{};
  float baseX_ = 1.f, baseY_ = 0.f;
};

// Global LFO phases of one channel: they run while the transport plays, frame
// by frame like a voice, so the result does not depend on the block size.
bool insHasGlobalLfo(const InsParams& p);
void insAdvanceGlobal(const InsParams& p, std::array<double, InsParams::kTargets>& phase, int n, double framesPerBeat,
                      int sampleRate);

MUSIAN_ALWAYS_INLINE void InsBlock::envStep(InsEnvState& e, const InsEnvelope& p, const double* inc) {
  const float sus = std::clamp(p.sustain, 0.f, 1.f);
  switch (e.stage) {
    case 1:
      e.pos += inc[1];
      if (e.pos >= 1.0) {
        e.stage = 2;
        e.pos = 0.0;
        e.from = e.level;
      }
      break;
    case 2:
      e.pos += inc[2];
      e.level = e.from + (1.f - e.from) * static_cast<float>(warp(std::min(e.pos, 1.0), p.attackTension));
      if (e.pos >= 1.0) {
        e.level = 1.f;
        e.pos = 0.0;
        e.stage = inc[3] < 1.0 ? 3 : 4;
      }
      break;
    case 3:
      e.level = 1.f;
      e.pos += inc[3];
      if (e.pos >= 1.0) {
        e.pos = 0.0;
        e.stage = 4;
      }
      break;
    case 4:
      e.pos += inc[4];
      e.level = sus + (1.f - sus) * static_cast<float>(1.0 - warp(std::min(e.pos, 1.0), p.decayTension));
      if (e.pos >= 1.0) {
        e.level = sus;
        e.stage = 5;
      }
      break;
    case 5: e.level = sus; break;
    case 6:
      e.pos += inc[6];
      e.level = e.from * static_cast<float>(1.0 - warp(std::min(e.pos, 1.0), p.releaseTension));
      if (e.pos >= 1.0) {
        e.level = 0.f;
        e.stage = 7;
      }
      break;
    default: e.level = 0.f; break;
  }
}

MUSIAN_ALWAYS_INLINE bool InsBlock::step(InsVoice& v, double pan, double k, float& g, float& cL, float& cR, double& pitchOct,
                           float& tx, float& ty) const {
  const InsParams& ip = *p_;
  float envL[InsParams::kTargets] = {0, 0, 0, 0, 0};
  float lfoV[InsParams::kTargets] = {0, 0, 0, 0, 0};   // amount * ramp * value
  float rampV[InsParams::kTargets] = {0, 0, 0, 0, 0};  // |amount| * ramp
  for (int t = 0; t < InsParams::kTargets; ++t) {
    InsEnvState& e = v.env[static_cast<size_t>(t)];
    if (envOn[t] && e.stage == 0) {  // switched on mid-note: sustain
      e.stage = 5;
      e.level = std::clamp(ip.env[static_cast<size_t>(t)].sustain, 0.f, 1.f);
    }
    if (e.stage != 0) envStep(e, ip.env[static_cast<size_t>(t)], envInc_[t]);
    envL[t] = envOn[t] ? e.level : 0.f;
    if (lfoOn_[t]) {
      const InsLfo& l = ip.lfo[static_cast<size_t>(t)];
      const double age = static_cast<double>(v.frames);
      const double ramp = age < lfoD_[t] ? 0.0 : lfoA_[t] < 1.0 ? 1.0 : std::min(1.0, (age - lfoD_[t]) / lfoA_[t]);
      synth::Lfo osc{v.lfoPhase[static_cast<size_t>(t)]};
      lfoV[t] = l.amount * static_cast<float>(ramp) * osc.value(std::clamp(l.shape, 0, 2));
      rampV[t] = std::fabs(l.amount) * static_cast<float>(ramp);
    }
    v.lfoPhase[static_cast<size_t>(t)] += lfoInc_[t];
    wrap(v.lfoPhase[static_cast<size_t>(t)]);
  }
  ++v.frames;
  if (envOn[InsParams::kVolume]) {
    if (v.env[InsParams::kVolume].stage == 7) return false;
    g *= envL[InsParams::kVolume];
  }
  if (lfoOn_[InsParams::kVolume]) {
    // Depth d = |amount| * ramp, value l (amount's sign applied):
    // factor 1 - d (1 - l) / 2, in [1 - d, 1].
    g *= 1.f - (rampV[InsParams::kVolume] - lfoV[InsParams::kVolume]) / 2.f;
  }
  if (lfoOn_[InsParams::kPan]) {
    const double pp = std::clamp(pan + static_cast<double>(lfoV[InsParams::kPan]), -1.0, 1.0);
    double l, r;
    panLawGains(panLaw, pp, k, l, r);
    cL = static_cast<float>(l);
    cR = static_cast<float>(r);
  }
  pitchOct = static_cast<double>(ip.env[InsParams::kPitch].amount) * envL[InsParams::kPitch] +
             static_cast<double>(lfoV[InsParams::kPitch]);
  tx = std::clamp(baseX_ + ip.env[InsParams::kModX].amount * envL[InsParams::kModX] + lfoV[InsParams::kModX], 0.f, 1.f);
  ty = std::clamp(baseY_ + ip.env[InsParams::kModY].amount * envL[InsParams::kModY] + lfoV[InsParams::kModY], 0.f, 1.f);
  return true;
}

MUSIAN_ALWAYS_INLINE void InsBlock::filterFrame(InsVoice& v, bool started, float tx, float ty, float& l, float& r) const {
  if (!v.filterOn) {  // a fresh voice starts at its target; a running one from bypass
    v.filterOn = true;
    // Note: a filter type change while playing switches topology at
    // once, and an envelope enabled mid-note starts at its sustain.
    v.fx = started ? 1.f : tx;
    v.fy = started ? 0.f : ty;
    v.coefLeft = 0;
  }
  v.fx += (tx - v.fx) * smooth_;
  v.fy += (ty - v.fy) * smooth_;
  // Control rate: coefficients every 16 frames (Fast LP: 32), counted
  // per voice so the result does not depend on the block size.
  if (--v.coefLeft <= 0) {
    v.coefLeft = type_ == 0 ? 32 : 16;
    const double fc = std::clamp(20.0 * std::pow(1000.0, static_cast<double>(v.fx)), 10.0, 0.45 * sr_);
    const double gg = std::tan(kPi * fc / sr_);
    const bool svf = type_ >= 6;
    double q = 0.5 * std::pow(svf ? 48.0 : 24.0, static_cast<double>(v.fy));
    const bool twice = type_ == 5 || type_ == 7;
    if (twice) q = std::sqrt(q);
    const double kk = 1.0 / q;
    v.k = static_cast<float>(kk);
    v.a1 = static_cast<float>(1.0 / (1.0 + gg * (gg + kk)));
    v.a2 = static_cast<float>(gg) * v.a1;
    v.a3 = static_cast<float>(gg) * v.a2;
  }
  auto tpt = [&v](InsVoice::Stage& st, float x, float& bp) {
    const float v3 = x - st.ic2;
    const float v1 = v.a1 * st.ic1 + v.a2 * v3;
    const float v2 = st.ic2 + v.a2 * st.ic1 + v.a3 * v3;
    st.ic1 = 2.f * v1 - st.ic1;
    st.ic2 = 2.f * v2 - st.ic2;
    bp = v1;
    return v2;
  };
  float* io[2] = {&l, &r};
  for (int c = 0; c < 2; ++c) {
    const float x = *io[c];
    float bp = 0.f;
    const float lp = tpt(v.f1[c], x, bp);
    float y;
    switch (type_) {
      case 2: y = v.k * bp; break;                 // BP (peak 1)
      case 3: y = x - v.k * bp - lp; break;        // HP
      case 4: y = x - v.k * bp; break;             // Notch
      case 5:
      case 7: y = tpt(v.f2[c], lp, bp); break;     // LP x2
      default: y = lp; break;                      // Fast LP, LP, SVF LP
    }
    *io[c] = y;
  }
}

}  // namespace musian
