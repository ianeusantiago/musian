#pragma once

#include <array>
#include <atomic>
#include <cmath>

namespace musian {

// Built-in mixer effect. Constructed and prepare()d on the control thread;
// setParam()/setTempo() are atomic stores (any thread); reset()/process() run
// on the audio thread and never allocate, lock or do I/O. Parameters are
// normalised 0..1; each effect maps them to its units and smooths them.
class Effect {
 public:
  static constexpr int kMaxParams = 8;
  virtual ~Effect() = default;
  virtual int type() const = 0;
  virtual int paramCount() const = 0;

  void prepare(int sampleRate) {
    sr_ = sampleRate;
    smoothCoef_ = 1.f - std::exp(-1.f / (0.01f * static_cast<float>(sampleRate)));  // 10 ms
    onPrepare();
    reset();
  }
  void setParam(int k, float v01) { p_[k].store(v01, std::memory_order_relaxed); }
  float param(int k) const { return p_[k].load(std::memory_order_relaxed); }
  void setTempo(double bpm) { bpm_.store(bpm, std::memory_order_relaxed); }
  double tempo() const { return bpm_.load(std::memory_order_relaxed); }

  // Sidechain input for the next process() (audio thread; may be null).
  void setSidechain(const float* l, const float* r) {
    scL_ = l;
    scR_ = r;
  }

  virtual void reset() = 0;                              // clears state/tails
  virtual void process(float* l, float* r, int n) = 0;  // in place

 protected:
  virtual void onPrepare() {}
  // One-pole (10 ms) parameter smoother.
  struct Smooth {
    float cur = 0;
    float next(float target, float coef) { return cur += (target - cur) * coef; }
  };
  int sr_ = 48000;
  float smoothCoef_ = 0.002f;
  const float* scL_ = nullptr;
  const float* scR_ = nullptr;

 private:
  std::array<std::atomic<float>, kMaxParams> p_{};
  std::atomic<double> bpm_{120.0};
};

namespace fxmap {
inline float lin(float v, float lo, float hi) { return lo + (hi - lo) * v; }
inline float expo(float v, float lo, float hi) { return lo * std::pow(hi / lo, v); }
inline float dbToGain(float d) { return std::pow(10.f, d / 20.f); }
}  // namespace fxmap

}  // namespace musian
