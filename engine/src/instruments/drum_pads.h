#pragma once

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <memory>

#include "core/audio_buffer.h"
#include "instruments/instrument_base.h"

namespace musian {

// "Drum Pads" parameters, normalised 0..1 (v). The app mirrors the formulas.
namespace drumpads {
constexpr int kPads = 16;
// Pad p (0..15), parameter = p * kStride + offset. Volume, pan and the output
// act on what sounds; the others on the pad's next hit.
enum PadParam : int {
  kNote,       // round(127 v): the MIDI note that hits the pad
  kVolume,     // gain 1.25 v (0.8 = unity)
  kPan,        // 2 v - 1, added to the channel's
  kTune,       // 48 v - 24 semitones (continuous)
  kDecay,      // piece: its decay x 0.25 * 16^v (0.5 = x1). Samples: >= 0.5
               // whole; below, -60 dB in 2 (2v)^3 / (1 - 2v) s (min 5 ms)
  kChoke,      // round(16 v): 0 none; a hit silences the earlier ones of its group
  kSource,     // round(15 v): a Piece, kSamples, above: silent (reserved)
  kTone,       // brightness of the piece
  kCharacter,  // its second knob (noise, snap, spread...)
  kStride
};
constexpr int kOutput = kPads * kStride;  // gain 1.25 v (0.8 = unity)
constexpr int kParamCount = kOutput + 1;
enum Piece : int {
  kPieceKick, kPieceSnare, kPieceClap, kPieceClosedHat, kPieceOpenHat,
  kPieceTom, kPieceRim, kPieceCowbell, kPieceCrash, kPieceShaker,
  kPieceCount,
  kSamples = kPieceCount
};

// The default kit: synthesised, ascending from C5.
constexpr std::array<float, kParamCount> makeDefaults() {
  struct Pad {
    int piece;
    float tune, decay, tone, character;
    int choke;
  };
  constexpr Pad kKit[kPads] = {{kPieceKick, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceRim, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceSnare, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceClap, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceSnare, 3, 0.4f, 0.8f, 0.3f, 0},
                               {kPieceTom, -5, 0.6f, 0.5f, 0.5f, 0},
                               {kPieceClosedHat, 0, 0.5f, 0.5f, 0.5f, 1},
                               {kPieceTom, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceClosedHat, -2, 0.3f, 0.3f, 0.7f, 1},
                               {kPieceTom, 5, 0.45f, 0.5f, 0.5f, 0},
                               {kPieceOpenHat, 0, 0.5f, 0.5f, 0.5f, 1},
                               {kPieceKick, -2, 0.65f, 0.3f, 0.8f, 0},
                               {kPieceCrash, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceCowbell, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceShaker, 0, 0.5f, 0.5f, 0.5f, 0},
                               {kPieceCrash, -4, 0.4f, 0.3f, 0.8f, 0}};
  std::array<float, kParamCount> d{};
  for (int p = 0; p < kPads; ++p) {
    float* v = d.data() + p * kStride;
    v[kNote] = static_cast<float>(72 + p) / 127.f;
    v[kVolume] = 0.8f;
    v[kPan] = 0.5f;
    v[kTune] = (kKit[p].tune + 24.f) / 48.f;
    v[kDecay] = kKit[p].decay;
    v[kChoke] = static_cast<float>(kKit[p].choke) / 16.f;
    v[kSource] = static_cast<float>(kKit[p].piece) / 15.f;
    v[kTone] = kKit[p].tone;
    v[kCharacter] = kKit[p].character;
  }
  d[kOutput] = 0.8f;
  return d;
}
inline constexpr std::array<float, kParamCount> kDefaults = makeDefaults();
}  // namespace drumpads

// Sixteen one-shot pads (note length ignored; slides do nothing, porta notes
// are plain hits), each a synthesised piece or up to four samples switched by
// velocity. A pad overlaps its previous hit once; older ones fade over 5 ms.
// Hits on one frame never choke each other, whatever their order. Per-note
// release scales the decay, Mod X offsets the tone, Mod Y the character.
class DrumPads final : public InstrumentBase {
 public:
  static constexpr int kPads = drumpads::kPads;
  static constexpr int kLayers = 4;
  static constexpr int kSlots = 192;  // 16 pads x 2 hits x 4 layers, plus fading ones

  explicit DrumPads(int sampleRate);
  ~DrumPads() override;
  int type() const override { return kDrumPads; }

  // Control thread; false on a bad index. buffer null: only the range of a
  // loaded layer (false when empty).
  bool setLayer(int pad, int layer, std::shared_ptr<const AudioBuffer> buffer, float velLo, float velHi);
  bool clearLayer(int pad, int layer);
  bool setInsert(int pad, int insert);  // -1 = the channel's
  void flushParams() override;

  void padOn(int pad, float velocity) override;
  bool rising() const override;
  bool reaches(const bool* audible, int inserts, int insert) const override;
  int activeVoices() const;  // tests: sounding, not fading out

 private:
  // The samples of every pad: immutable once published. The audio thread keeps
  // a replaced kit until the last voice reading it has faded, then hands it
  // back to be freed on the control thread.
  struct Layer {
    std::shared_ptr<const AudioBuffer> buffer;
    float lo = 0.f, hi = 1.f;
  };
  struct Kit {
    std::array<std::array<Layer, kLayers>, kPads> pads;
  };
  struct Voice {
    bool on = false;
    float fade = 1.f, fadeStep = 0.f;  // step > 0: fading out
    uint64_t age = 0;
    uint32_t hit = 0;  // of its pad
    int pad = 0, choke = 0, piece = 0;
    int64_t frame = 0;
    float gain = 1.f, panOff = 0.f;
    // Samples.
    const Kit* kit = nullptr;
    const AudioBuffer* buf = nullptr;
    const float* srcL = nullptr;
    const float* srcR = nullptr;
    int64_t frames = 0;
    double pos = 0.0, rate = 1.0;
    float env = 1.f, envMul = 1.f;
    // Pieces: two swept sines, six squares and noise through one filter.
    double phase[2] = {0.0, 0.0}, dt[2] = {0.0, 0.0};
    float amp[2] = {0.f, 0.f}, ampMul[2] = {0.f, 0.f};
    float sweep = 0.f, sweepMul = 0.f;
    double sqPhase[6] = {}, sqDt[6] = {};
    float metal = 0.f, noise = 0.f;
    float nEnv = 0.f, nMul = 0.f, tailMul = 0.f, attack = 0.f, attackStep = 0.f;
    int bursts = 0, burstEvery = 0;
    uint32_t rng = 1;
    float ic1 = 0.f, ic2 = 0.f, a1 = 1.f, a2 = 0.f, a3 = 0.f, k = 1.f;
    bool highpass = false;
    float drive = 1.f, dc = 0.f;
  };

  void beginBlock() override;
  void endBlock(int n) override;
  void startNote(const Event& e) override;
  void releaseVoices() override;
  void clearVoices() override;
  bool sounding() const override;
  void renderSpan(int at, int n) override;
  void finishChunk(int n) override;
  void beginExportHook() override;

  float pad(int p, int param) const { return t(p * drumpads::kStride + param); }
  void hitPad(int p, const Event& e);
  Voice& newVoice(int p, const Event& e);
  void initPiece(Voice& v, int piece, double semis, float tone, float character, double decay);
  bool renderPiece(Voice& v, float* out, int n, double factor);  // false: ended
  bool renderSample(Voice& v, float* l, float* r, int n, double factor);
  static void fadeVoice(Voice& v, int frames);
  void readInserts();
  void publishKit();
  void adoptKits();
  void retireKits();

  // Control thread.
  Kit kit_;
  std::array<std::atomic<int>, kPads> insert_;
  // The newest kit, until the audio thread takes it: one published before that
  // replaces it, so the last one always lands.
  std::atomic<Kit*> mail_{nullptr};
  SpscQueue<Kit*, 32> retireQ_;
  // Audio thread.
  static constexpr int kOldKits = 8;
  Kit* current_;
  Kit* waiting_ = nullptr;  // taken, no room for the one it replaces yet
  std::array<Kit*, kOldKits> old_{};
  std::array<Voice, kSlots> voices_{};
  std::array<Route, kPads> routes_{};
  std::array<int, kPads> padInsert_{};
  std::array<uint32_t, kPads> hits_{};
  std::array<bool, kPads> used_{};
  float padL_[kPads][kTick] = {}, padR_[kPads][kTick] = {};
  uint64_t counter_ = 0;
  uint32_t hitCount_ = 0;  // seeds the noise; restarts with the transport
  bool wasPlaying_ = false;
  int chokeFrames_;  // 5 ms
  double noiseGain_;  // white noise: as loud per Hz at every rate
  float dcA_;
};

}  // namespace musian
