#pragma once
// Deterministic capture backend for tests: no thread, the test calls feed()
// (acting as the capture thread) to deliver sine frames to the engine.

#include <atomic>
#include <cmath>
#include <functional>
#include <vector>

#include "platform/wasapi_capture.h"

namespace musian {

class FakeCaptureSource final : public CaptureSource {
 public:
  FakeCaptureSource(int rate, int channels, int latency, Callback cb, double f0, double f1)
      : rate_(rate), ch_(channels), lat_(latency), cb_(std::move(cb)), f0_(f0), f1_(f1) {}
  void close() override {
    cb_ = nullptr;
    if (onClose_) onClose_();
    onClose_ = nullptr;
  }
  // The engine destroys a source right after close().
  void onClose(std::function<void()> f) { onClose_ = std::move(f); }
  int sampleRate() const override { return rate_; }
  int channels() const override { return ch_; }
  int latencyFrames() const override { return lat_; }
  bool healthy() const override { return healthy_.load(std::memory_order_acquire); }

  // Delivers `frames` frames: channel 0 sine at f0, channel 1 at f1 (amp 0.5).
  void feed(int frames) {
    if (!cb_ || !healthy()) return;
    buf_.resize(static_cast<size_t>(frames) * static_cast<size_t>(ch_));
    constexpr double kTwoPi = 6.283185307179586;
    for (int i = 0; i < frames; ++i, ++n_) {
      const double t = static_cast<double>(n_) / rate_;
      for (int c = 0; c < ch_; ++c)
        buf_[static_cast<size_t>(i * ch_ + c)] =
            ramp ? static_cast<float>(static_cast<double>(n_) * 1e-6)
            : n_ == marker ? 1.f : static_cast<float>(0.5 * std::sin(kTwoPi * (c == 0 ? f0_ : f1_) * t));
    }
    cb_(buf_.data(), frames, ch_, rate_, glitch);
    glitch = false;
  }
  // Source time passes without delivering frames (a stall: data lost).
  void skip(int frames) { n_ += frames; }
  int64_t sourceFrame() const { return n_; }
  int64_t marker = -1;  // source frame written as 1.0 (impulse)
  bool ramp = false;    // each frame carries its own number x 1e-6
  bool glitch = false;  // next feed() reports a discontinuity
  void unplug() { healthy_.store(false, std::memory_order_release); }

 private:
  int rate_, ch_, lat_;
  Callback cb_;
  std::function<void()> onClose_;
  double f0_, f1_;
  int64_t n_ = 0;
  std::vector<float> buf_;
  std::atomic<bool> healthy_{true};
};

class FakeCaptureBackend final : public CaptureBackend {
 public:
  FakeCaptureBackend(int rate, int channels, int latency, double f0 = 1000.0, double f1 = 1500.0)
      : rate_(rate), ch_(channels), lat_(latency), f0_(f0), f1_(f1) {}
  std::vector<InputDeviceInfo> devices() override { return {{"fake-1", "Fake Mic", ch_, true}}; }
  std::unique_ptr<CaptureSource> open(const std::string& id, CaptureSource::Callback cb, int* err) override {
    if (id != "fake-1") {
      *err = kMissing;
      return nullptr;
    }
    if (deny) {
      *err = kDenied;
      return nullptr;
    }
    auto s = std::make_unique<FakeCaptureSource>(rate_, ch_, lat_, std::move(cb), f0_, f1_);
    last = s.get();
    s->onClose([this, p = last] {
      if (last == p) last = nullptr;
    });
    return s;
  }
  bool deny = false;
  FakeCaptureSource* last = nullptr;  // most recently opened source (owned by the engine), null once closed

 private:
  int rate_, ch_, lat_;
  double f0_, f1_;
};

}  // namespace musian
