#pragma once

#include <algorithm>
#include <cmath>

// Musian Synth parameters. Every parameter is normalised 0..1 on the API; the
// functions below map it to physical units (and back, for tests/presets).
namespace musian::synth {

enum Wave { kWaveSine, kWaveTriangle, kWaveSquare, kWaveSaw, kWaveNoise, kWaveCount };
enum FilterType { kFilterLp, kFilterHp, kFilterBp, kFilterTypeCount };
enum LfoShape { kLfoSine, kLfoTriangle, kLfoSquare, kLfoShapeCount };
enum LfoTarget { kTargetVolume, kTargetPitch, kTargetCutoff, kTargetPan, kTargetCount };
enum LfoSync { kSync16th, kSync8th, kSyncQuarter, kSyncHalf, kSyncBar, kSync2Bars, kSyncCount };

enum Param : int {
  // Oscillator o (0..2) parameter p = kOsc1Wave + o * kOscStride + offset.
  kOsc1Wave, kOsc1Level, kOsc1Coarse, kOsc1Fine, kOsc1Detune, kOsc1Pan,
  kOsc2Wave, kOsc2Level, kOsc2Coarse, kOsc2Fine, kOsc2Detune, kOsc2Pan,
  kOsc3Wave, kOsc3Level, kOsc3Coarse, kOsc3Fine, kOsc3Detune, kOsc3Pan,
  kFilterType, kFilterCutoff, kFilterRes, kFilterKeyTrack, kFilterEnvAmt,
  kFilterAttack, kFilterDecay, kFilterSustain, kFilterRelease,
  kAmpDelay, kAmpAttack, kAmpHold, kAmpDecay, kAmpSustain, kAmpRelease,
  kLfoShapeP, kLfoTempo, kLfoRate, kLfoSync, kLfoAmount, kLfoTarget, kLfoDelay,
  kMono, kGlide, kVelSens,
  kParamCount
};
constexpr int kOscStride = kOsc2Wave - kOsc1Wave;
constexpr int kLfoShape = kLfoShapeP;

constexpr double kEnvMaxSec = 10.0;   // attack/decay/release
constexpr double kShortMaxSec = 2.0;  // delay/hold, LFO delay
constexpr double kGlideMaxSec = 1.0;

// Discrete choices: index = round(v * (count - 1)).
inline int choice(float v, int count) {
  return std::clamp(static_cast<int>(std::lround(v * static_cast<float>(count - 1))), 0, count - 1);
}
inline float normChoice(int i, int count) { return static_cast<float>(i) / static_cast<float>(count - 1); }
inline bool toggle(float v) { return v >= 0.5f; }
// Times: seconds = max * v^3.
inline double timeSec(float v, double maxSec) { return maxSec * static_cast<double>(v) * v * v; }
inline float normTime(double sec, double maxSec) { return static_cast<float>(std::cbrt(sec / maxSec)); }
inline double cutoffHz(float v) { return 20.0 * std::pow(1000.0, static_cast<double>(v)); }
inline float normCutoff(double hz) { return static_cast<float>(std::log(hz / 20.0) / std::log(1000.0)); }
inline double resonanceQ(float v) { return 0.5 * std::pow(24.0, static_cast<double>(v)); }
inline double lfoHz(float v) { return 0.05 * std::pow(600.0, static_cast<double>(v)); }
inline float normLfoHz(double hz) { return static_cast<float>(std::log(hz / 0.05) / std::log(600.0)); }
inline double coarseSemis(float v) { return std::round(v * 48.0 - 24.0); }
inline double fineCents(float v) { return v * 200.0 - 100.0; }
inline double detuneCents(float v) { return v * 50.0; }
inline double bipolar(float v) { return v * 2.0 - 1.0; }  // pan, filter env amount
inline double syncBeats(int i) {
  constexpr double kBeats[kSyncCount] = {0.25, 0.5, 1.0, 2.0, 4.0, 8.0};
  return kBeats[std::clamp(i, 0, kSyncCount - 1)];
}

// Defaults (normalised). Times: cbrt(sec / max).
constexpr float kDefaults[kParamCount] = {
    0.75f, 1.f, 0.5f, 0.5f, 0.f, 0.5f,  // osc1 Serra 100 %
    0.75f, 0.f, 0.5f, 0.5f, 0.f, 0.5f,  // osc2 Serra 0 %
    0.5f,  0.f, 0.5f, 0.5f, 0.f, 0.5f,  // osc3 Quadrada 0 %
    0.f, 1.f, 0.f, 0.f, 0.5f,           // LP, 20 kHz, Q 0.5, key 0, env 0
    0.f, 0.3107233f, 0.f, 0.3107233f,   // filter A 0, D 300 ms, S 0, R 300 ms
    0.f, 0.0584804f, 0.f, 0.3107233f, 0.8f, 0.2714418f,  // amp 0/2 ms/0/300 ms/80 %/200 ms
    0.f, 0.f, 0.7199f, 0.4f, 0.f, 0.f, 0.f,  // LFO sine, free 5 Hz, 1/4, 0 %, Volume, 0 s
    0.f, 0.f, 0.7f,                          // poly, glide 0, velocity 70 %
};

}  // namespace musian::synth
