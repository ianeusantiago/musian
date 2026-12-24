#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>

#include "instruments/instrument_base.h"

namespace musian {

// "Musian Kick" parameters, normalised 0..1 (v). The app mirrors the formulas.
namespace kick {
enum Param : int {
  kMaxFreq,    // start frequency 100 * 40^v Hz (100 Hz .. 4 kHz)
  kMinFreq,    // end frequency 20 * 10^v Hz (20 .. 200 Hz)
  kFreqDecay,  // T = max(1 ms, 2 v^3 s): f(t) = min + (max - min) e^(-5 t / T)
  kVolDecay,   // T = max(5 ms, 4 v^3 s): -60 dB T seconds after the hold
  kHold,       // 0.5 v^3 s at full level before the decay
  kClick,      // click level 0..1
  kClickTone,  // click centre 500 * 16^v Hz (500 Hz .. 8 kHz)
  kDrive,      // distortion tanh(g x) / tanh(g), g = 30 v^2 (0 = clean)
  kOutput,     // gain 1.25 v (0.8 = unity)
  kKeyTrack,   // >= 0.5: the key transposes (C5 = as set)
  kVelSens,    // gain 1 - v (1 - velocity)
  kParamCount
};
inline constexpr std::array<float, kParamCount> kDefaults = {
    0.3758046f,  // 400 Hz
    0.39794f,    // 50 Hz
    0.3914868f,  // 120 ms
    0.5f,        // 500 ms
    0.3419952f,  // 20 ms
    0.3f, 0.5f,  // click 30 %, 2 kHz
    0.2f, 0.8f, 0.f, 0.7f};
inline double maxHz(float v) { return 100.0 * std::pow(40.0, static_cast<double>(v)); }
inline double minHz(float v) { return 20.0 * std::pow(10.0, static_cast<double>(v)); }
inline double cube(float v) { return static_cast<double>(v) * v * v; }
inline double freqDecaySec(float v) { return std::max(0.001, 2.0 * cube(v)); }
inline double volDecaySec(float v) { return std::max(0.005, 4.0 * cube(v)); }
inline double holdSec(float v) { return 0.5 * cube(v); }
inline double clickHz(float v) { return 500.0 * std::pow(16.0, static_cast<double>(v)); }
inline double driveGain(float v) { return 30.0 * static_cast<double>(v) * v; }
}  // namespace kick

// Monophonic sine sweep: every hit restarts the phase while the previous one
// fades over 2 ms. Sweep, amplitude and distortion run at 4x the rate; the
// decimator's delay is taken out by starting the core early, so a hit is on
// time. A one-shot: the note length is ignored. Per-note release scales the
// volume decay, Mod X offsets the start frequency, Mod Y the distortion.
class Kick final : public InstrumentBase {
 public:
  explicit Kick(int sampleRate);
  int type() const override { return kKick; }

 private:
  static constexpr int kOver = 4;
  static constexpr int kTaps = 65;                       // odd: the delay is a whole number
  static constexpr int kLead = (kTaps - 1) / 2 / kOver;  // of output frames
  static constexpr int kRing = 128;
  static constexpr int kSlots = 8;  // the sounding hit and the ones fading out
  struct Voice {
    bool on = false;
    float fade = 1.f, fadeStep = 0.f;  // step > 0: fading out
    uint64_t age = 0;
    double cur = 72, target = 72, glideStep = 0, fine = 0;
    int color = 0;
    float vel = 1.f, volMul = 1.f, panOff = 0.f, relMul = 1.f, modX = 0.f, modY = 0.f;
    int64_t frame = 0;  // core frames generated (kLead ahead of the output)
    int64_t hold = 0;
    double phase = 0.0, fEnv = 1.0, aEnv = 1.0;
    double fLo = 0.0, fSpan = 0.0, fMul = 1.0, aMul = 1.0;  // cycles per 4x sample, per 4x sample
    float drive = 0.f, driveInv = 1.f;
    float gL = 0.f, gR = 0.f;
    // Click: a short band-passed noise burst, the same for every hit.
    uint32_t rng = 0;
    float cEnv = 0.f, ic1 = 0.f, ic2 = 0.f;
    float a1 = 1.f, a2 = 0.f, a3 = 0.f;
    std::array<float, kRing * 2> ring{};
    int at = 0;
  };
  void startNote(const Event& e) override;
  void startSlide(const Event& e) override;
  void releaseVoices() override;
  void clearVoices() override;
  bool sounding() const override;
  void renderSpan(int at, int n) override;
  void control(Voice& v);
  void core(Voice& v, int samples);  // generates 4x samples
  static void fadeVoice(Voice& v, int frames);

  std::array<Voice, kSlots> voices_{};
  uint64_t counter_ = 0;
  float clickMul_, noiseGain_, dcA_;
  int retrigger_;  // 2 ms
  float dcL_ = 0.f, dcR_ = 0.f;
};

}  // namespace musian
