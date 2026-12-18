#pragma once

#include <array>
#include <atomic>
#include <vector>

#include "core/biquad.h"
#include "core/spsc_queue.h"

namespace musian {

// Sets FTZ/DAZ for the current scope on x86 (restored on exit); no-op elsewhere.
class ScopedFlushDenormals {
 public:
  ScopedFlushDenormals();
  ~ScopedFlushDenormals();
  ScopedFlushDenormals(const ScopedFlushDenormals&) = delete;
  ScopedFlushDenormals& operator=(const ScopedFlushDenormals&) = delete;

 private:
  unsigned old_ = 0;
};

// FL-style mixer: insert 0 = Master, 1..32 = inserts that all feed Master.
// Sources add into busL/busR(i); process() runs the inserts and writes the
// interleaved output. Control setters (one control thread) publish through
// atomics and an SPSC queue (EQ coefficients); process() is real-time safe.
class Mixer {
 public:
  static constexpr int kInserts = 33;
  static constexpr int kMaxBlock = 4096;
  static constexpr int kBands = 3;

  explicit Mixer(int sampleRate);

  // Control thread. 0 ok, -1 invalid insert or value.
  int setVolume(int i, float v);  // 0..1.25
  int setPan(int i, float p);     // -1..1
  int setMute(int i, bool m);
  int setSolo(int i, bool s);
  int setStereoSep(int i, float s);  // -1..1
  int setPhaseInvert(int i, bool on);
  int setSwap(int i, bool on);
  int setEq(int i, int band, float freqHz, float gainDb);  // 20..20000 Hz, -18..18 dB
  int peaks(float* out);  // 33*2 (L,R), resets
  static bool validInsert(int i) { return i >= 0 && i < kInserts; }

  // Audio thread.
  float* busL(int i) { return bus_.data() + static_cast<size_t>(i) * 2 * kMaxBlock; }
  float* busR(int i) { return busL(i) + kMaxBlock; }
  void clear(int n);
  // extraL/R (may be null) join Master after the solo gate (e.g. metronome).
  void process(int n, float masterVolume, const float* extraL, const float* extraR, float* out,
               float* peakL, float* peakR);

 private:
  struct Ramp {
    float cur = 0, target = 0, inc = 0;
    int left = 0;
    void init(float v) { cur = target = v; }
    void set(float t, int frames) {
      if (t == target) return;
      target = t;
      left = frames;
      inc = (target - cur) / static_cast<float>(frames);
    }
    float next() {
      if (left > 0 && --left == 0) cur = target;
      else if (left > 0) cur += inc;
      return cur;
    }
  };
  struct Params {
    std::atomic<float> vol{1.f}, pan{0.f}, sep{0.f};
    std::atomic<bool> mute{false}, solo{false}, phase{false}, swap{false};
  };
  struct EqMsg {
    int insert = 0;
    std::array<BiquadCoeffs, kBands> c{};
    std::array<bool, kBands> on{};
  };
  struct State {
    Ramp vol, pan, gate, sep, phase, swap;
    std::array<BiquadCoeffs, kBands> c{};
    std::array<bool, kBands> on{};
    BiquadState s[kBands][2];
  };
  struct Band {
    float freq, gain;
  };

  void flushEq();  // control thread: retry queued EQ updates
  void processInsert(int i, int n, float gateTarget);

  int sampleRate_;
  int fade_;
  std::vector<float> bus_;
  std::array<Params, kInserts> params_;
  std::array<State, kInserts> st_;
  Ramp direct_;  // sources routed straight to Master (solo gate)
  std::array<std::atomic<float>, kInserts * 2> peak_{};
  SpscQueue<EqMsg, 256> eqQ_;
  // Control-thread EQ state.
  std::array<std::array<Band, kBands>, kInserts> bands_{};
  std::array<bool, kInserts> eqDirty_{};
};

}  // namespace musian
