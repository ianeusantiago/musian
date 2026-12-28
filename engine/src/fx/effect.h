#pragma once

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <utility>

#include "core/auto_value.h"

namespace musian {

struct ScopePoint;

// Built-in mixer effect. Constructed and prepare()d on the control thread;
// setParam()/setTempo() are atomic stores (any thread); reset()/process() run
// on the audio thread and never allocate, lock or do I/O. Parameters are
// normalised 0..1; each effect maps them to its units and smooths them.
class Effect {
 public:
  static constexpr int kMaxParams = 32;
  virtual ~Effect() = default;
  virtual int type() const = 0;
  virtual int paramCount() const = 0;

  void prepare(int sampleRate) {
    sr_ = sampleRate;
    smoothCoef_ = 1.f - std::exp(-1.f / (0.01f * static_cast<float>(sampleRate)));  // 10 ms
    onPrepare();
    reset();
  }
  void setParam(int k, float v01) { p_[k].set(v01); }
  // Automation write (audio thread, before process()): the next process()
  // reaches the value by a linear ramp over `frames` (one control tick)
  // instead of the 10 ms smoother. Manual setParam() keeps the smoother.
  void setParamAutomated(int k, float v01, int frames) {
    p_[k].automate(v01);
    auto_[k] = frames < 1 ? 1 : frames;
    automated_ = true;
  }
  // Audio thread: automated parameters go back to their knobs, by the 10 ms
  // smoother; or, when the insert is still, on the next frame.
  void releaseAutomation(bool still) {
    if (!automated_) return;
    automated_ = false;
    for (AutoValue& p : p_) p.release();
    if (!still) return;
    auto_.fill(1);
    settle_ = true;
  }
  float param(int k) const { return p_[k].get(); }
  void setTempo(double bpm) { bpm_.store(bpm, std::memory_order_relaxed); }
  // Audio thread: the tempo map's local tempo, 0 = none (the project BPM).
  void setRenderTempo(double bpm) { renderBpm_ = bpm; }
  double tempo() const { return renderBpm_ > 0.0 ? renderBpm_ : bpm_.load(std::memory_order_relaxed); }

  // Sidechain input for the next process() (audio thread; may be null).
  void setSidechain(const float* l, const float* r) {
    scL_ = l;
    scR_ = r;
  }

  // Tests: the value the smoother currently applies (units of param k as the
  // effect smooths them; default: the raw target).
  virtual float smoothedForTest(int k) const { return param(k); }
  // Time spent in process() as a share of the block time (see LoadMeter):
  // kept here, so it goes with the effect when its slot moves.
  void addLoad(int64_t ns) { loadNs_ += ns; }  // renderer
  void closeLoad(double windowNs) {            // renderer; 0 = clear
    load_.store(windowNs > 0.0 ? static_cast<float>(static_cast<double>(loadNs_) / windowNs) : 0.f, std::memory_order_relaxed);
    loadNs_ = 0;
  }
  float load() const { return load_.load(std::memory_order_relaxed); }

  // Clears state/tails, pending automation ramps and every smoother's ramp
  // (the effect's onReset() then sets each smoother to its param via set()).
  void reset() {
    auto_.fill(0);
    settle_ = false;
    onReset();
  }
  // While an audible echo is still to come (nothing sounds until then): the
  // frames of silence before it, at most. 0 = none due. Renderer only.
  virtual int echoDue() const { return 0; }
  static constexpr float kAudible = 3.1622776e-5f;  // -90 dBFS

  // Export begin / end: parameters automated live go back to their knobs, then
  // return (see AutoValue). The caller reset()s after either.
  void beginExport() {
    for (AutoValue& p : p_) p.beginExport();
    exporting_ = true;
  }
  void endExport() {
    if (!exporting_) return;  // set during the export
    for (AutoValue& p : p_) p.endExport();
    exporting_ = false;
  }
  virtual void process(float* l, float* r, int n) = 0;  // in place
  // True: process() never changes the sound. The mixer passes it by, and an
  // insert that holds nothing else can still go idle.
  virtual bool transparent() const { return false; }
  // Where the effect's input can be watched, or null.
  virtual ScopePoint* scopePoint() { return nullptr; }
  // Applies the linear phase/delay of this effect's wet path to a copy of its
  // dry input, in place, so a partial slot mix does not comb. Default: no
  // shift. The mixer calls it once right after every process(), with the same
  // input and n, whatever the mix (own state stays warm). Audio thread:
  // no allocation; n is at most Mixer::kMaxBlock. An override with a shift
  // that moves (smoothed crossovers) must reuse the per-sample values its
  // process() just computed for this block, never smooth them again. Any
  // filter state of its own is separate from process() and is cleared in
  // onReset().
  virtual void alignDry(float* l, float* r, int n) {
    (void)l;
    (void)r;
    (void)n;
  }

 protected:
  virtual void onPrepare() {}
  virtual void onReset() = 0;
  // One-pole (10 ms) parameter smoother, or a linear ramp once arm()ed.
  struct Smooth {
    float cur = 0, inc = 0, end = 0;
    int left = 0;
    // Jumps to v and drops any ramp (reset).
    void set(float v) {
      cur = end = v;
      inc = 0;
      left = 0;
    }
    float next(float target, float coef) {
      if (left > 0) return cur = --left == 0 ? end : cur + inc;
      return cur += (target - cur) * coef;
    }
    // next(), landing exactly on the target: within eps of it, or where the
    // step has become too small to move a float (which can be further away).
    float settle(float target, float coef, float eps) {
      const float before = cur;
      next(target, coef);
      if (left == 0 && (cur == before || std::fabs(cur - target) < eps)) cur = target;
      return cur;
    }
  };
  // Call at the start of process(n) for each smoothed param k (target in the
  // smoother's units): a pending automation write ramps linearly over the
  // frames given to setParamAutomated (one control tick), across calls.
  void arm(Smooth& s, int k, float target, int n) {
    (void)n;  // the ramp carries over process() calls: always auto_[k] frames
    const int frames = auto_[k];
    if (frames <= 0) return;
    auto_[k] = 0;
    s.end = target;
    s.left = frames;
    s.inc = (target - s.cur) / static_cast<float>(frames);
  }
  // For what arm() does not reach (the crossfades of a type or a count, a gate): true
  // once when it has to stand at its end now, as after a reset.
  bool takeSettle() { return std::exchange(settle_, false); }
  int sr_ = 48000;
  float smoothCoef_ = 0.002f;
  const float* scL_ = nullptr;
  const float* scR_ = nullptr;

 private:
  std::array<AutoValue, kMaxParams> p_{};
  bool exporting_ = false;  // renderer
  bool settle_ = false;     // audio thread only
  bool automated_ = false;  // since the last release; audio thread only
  std::array<int, kMaxParams> auto_{};  // pending ramp frames  // audio thread only
  std::atomic<double> bpm_{120.0};
  double renderBpm_ = 0.0;  // audio thread only
  int64_t loadNs_ = 0;       // audio thread only
  std::atomic<float> load_{0.f};
};

namespace fxmap {
inline float lin(float v, float lo, float hi) { return lo + (hi - lo) * v; }
inline float expo(float v, float lo, float hi) { return lo * std::pow(hi / lo, v); }
inline float dbToGain(float d) { return std::pow(10.f, d / 20.f); }
}  // namespace fxmap

}  // namespace musian
