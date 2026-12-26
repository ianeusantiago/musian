#pragma once

#include <atomic>

namespace musian {

// A parameter with a knob (control thread) that automation can override (audio
// thread). The last write wins; the knob value is kept so an export can start
// from it, whatever automation left behind while playing.
class AutoValue {
 public:
  AutoValue(float v = 0.f) : v_(v), knob_(v) {}
  float get() const { return v_.load(std::memory_order_acquire); }
  void set(float v) {  // the knob first: see release()
    knob_.store(v, std::memory_order_release);
    v_.store(v, std::memory_order_release);
  }
  void automate(float v) { v_.store(v, std::memory_order_release); }

  // Automation lets go (audio thread): back to the knob. One moved right now
  // wins: set() either finds this done and writes over it, or is seen here.
  void release() {
    for (float k = knob_.load(std::memory_order_acquire);;) {
      float v = v_.load(std::memory_order_acquire);
      if (v != k) v_.compare_exchange_strong(v, k, std::memory_order_acq_rel);
      const float now = knob_.load(std::memory_order_acquire);
      if (now == k) return;
      k = now;
    }
  }

  // Export begin / end, on the renderer while no control thread writes: back
  // to the knob, then to the live value unless the knob moved meanwhile.
  void beginExport() {
    live_ = get();
    liveKnob_ = knob_.load(std::memory_order_acquire);
    automate(liveKnob_);
  }
  void endExport() {
    const float k = knob_.load(std::memory_order_acquire);
    automate(k == liveKnob_ ? live_ : k);
  }

 private:
  std::atomic<float> v_, knob_;
  float live_ = 0.f, liveKnob_ = 0.f;
};

}  // namespace musian
