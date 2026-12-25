#pragma once

#include <array>
#include <cstdint>

#include "core/ins_mod.h"
#include "instruments/instrument_base.h"
#include "instruments/wavetables.h"

namespace musian {

// "Tri Osc" parameters, normalised 0..1 (v). The app mirrors the formulas.
namespace triosc {
// Oscillator o (0..2), parameter p = o * kStride + offset.
enum OscParam : int {
  kWave,         // round(5 v): 0 sine, 1 triangle, 2 square, 3 saw, 4 rounded saw, 5 noise
  kVolume,       // linear 0..1
  kPan,          // 2 v - 1, equal power
  kCoarse,       // round(48 v - 24) semitones
  kFine,         // 200 v - 100 cents
  kPhase,        // 360 v degrees
  kDetune,       // 200 v - 100 cents from the left side to the right one
  kStereoPhase,  // right side ahead by 360 v degrees
  kInvert,       // >= 0.5: polarity inverted
  kStride
};
enum Param : int {
  kRandomPhase = 3 * kStride,  // random offset of up to v cycles per note and oscillator
  kAm,                         // >= 0.5: oscillator 3 modulates 1 and 2 (its volume = depth), unheard itself
  kParamCount
};
constexpr int kWaveCount = 6;
constexpr int kNoiseWave = 5;
inline constexpr std::array<float, kParamCount> kDefaults = {
    0.6f, 1.f, 0.5f, 0.5f, 0.5f, 0.f, 0.5f, 0.f, 0.f,  // saw 100 %
    0.4f, 0.f, 0.5f, 0.5f, 0.5f, 0.f, 0.5f, 0.f, 0.f,  // square 0 %
    0.f,  0.f, 0.5f, 0.5f, 0.5f, 0.f, 0.5f, 0.f, 0.f,  // sine 0 %
    0.f,  0.f};
}  // namespace triosc

// Three band-limited oscillators, 16 voices. No filter or envelope of its
// own: the channel's INS tab (volume, pan, pitch, Mod X / Y envelopes and LFOs,
// channel filter) runs per voice exactly as in the sampler. Without an INS
// volume envelope a note ends with a 10 ms release.
class TriOsc final : public InstrumentBase {
 public:
  static constexpr int kPolyphony = 16;
  static constexpr int kSlots = kPolyphony * 2;  // stolen voices fade in spare slots

  explicit TriOsc(int sampleRate);
  int type() const override { return kTriOsc; }
  bool rising() const override;

 private:
  struct Osc {
    double run[2] = {0.0, 0.0};  // phase per side, offsets excluded
    double random = 0.0;
    uint32_t rng = 1;
    // Control rate.
    double dt[2] = {0.0, 0.0}, off[2] = {0.0, 0.0};
    WaveTables::Pick pick[2];
    float gl = 0.f, gr = 0.f;
    bool stereo = false, noise = false;  // noise: `pick` is not set
  };
  struct Voice {
    bool on = false;
    float fade = 1.f, fadeStep = 0.f;  // step > 0: fading out
    uint64_t age = 0;
    int64_t frame = 0, left = 0;  // since the onset; to the note-off (0 = released)
    uint32_t tag = 0;             // live note
    double cur = 60, target = 60, glideStep = 0;
    int color = 0;
    float gain = 1.f, panOff = 0.f, relMul = 1.f, modX = 0.f, modY = 0.f;
    std::array<Osc, 3> osc;
    InsVoice ins;
  };
  void beginBlock() override;
  void endBlock(int n) override;
  void startNote(const Event& e) override;
  void startSlide(const Event& e) override;
  void endNote(uint32_t tag) override;
  void releaseVoices() override;
  void clearVoices() override;
  bool sounding() const override;
  void renderSpan(int at, int n) override;
  void prepare(size_t i);  // the voice's INS constants for this block
  void control(Voice& v, double pitchFactor);
  static void fadeVoice(Voice& v, int frames);

  const WaveTables& tables_;
  std::array<Voice, kSlots> voices_{};
  std::array<InsBlock, kSlots> ins_{};
  std::array<double, InsParams::kTargets> globalLfo_{};
  uint64_t counter_ = 0;
  uint32_t noteCount_ = 0;  // seeds the random phases; restarts with the transport
  bool wasPlaying_ = false;
};

}  // namespace musian
