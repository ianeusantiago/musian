// Oboe low-latency output device (Android only).
#ifdef __ANDROID__

#include <oboe/Oboe.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>

#include "platform/audio_device.h"

namespace musian {
namespace {

constexpr int kChannels = 2;
constexpr int kMaxChunk = 4096;  // engine scratch size
constexpr auto kRetryDelay = std::chrono::milliseconds(500);

// All state Oboe's threads can reach lives here, heap-allocated and shared.
// Oboe's streams hold it via shared_ptr callbacks and the reopen worker holds
// its own reference, so a late onErrorAfterClose (Oboe runs it on its own
// detached thread) never touches a destroyed object, even after ~OboeDevice.
// The stream_ -> State -> stream_ cycle is broken in close().
// Residual risk: none in our code; Oboe itself must not call the callbacks of
// a stream after close() returns (it guarantees this for the data callback).
class State final : public oboe::AudioStreamDataCallback,
                    public oboe::AudioStreamErrorCallback,
                    public std::enable_shared_from_this<State> {
 public:
  bool open(int rate, std::function<void(float*, int)> cb) {
    std::lock_guard lk(mu_);
    rate_ = rate;
    cb_ = std::move(cb);
    closing_ = false;
    reopenRequested_ = false;
    failed_.store(false, std::memory_order_release);
    if (!openStreamLocked()) {
      cb_ = nullptr;
      return false;
    }
    worker_ = std::thread([self = shared_from_this()] { self->reopenLoop(); });
    return true;
  }

  // Blocks until any in-flight callback has returned: Oboe's requestStop()
  // waits for the stream to stop and close() joins the callback thread, so no
  // callback runs after this returns.
  void close() {
    {
      std::lock_guard lk(mu_);
      closing_ = true;
      cv_.notify_all();
    }
    if (worker_.joinable()) worker_.join();  // no reopen can race with us now
    std::lock_guard lk(mu_);
    closeStreamLocked();
    cb_ = nullptr;
  }

  int bufferFrames() const { return bufferFrames_.load(std::memory_order_relaxed); }
  bool healthy() const { return !failed_.load(std::memory_order_acquire); }

  // Audio thread: real-time safe (no alloc, lock or log). cb_ is only written
  // while no stream is running.
  oboe::DataCallbackResult onAudioReady(oboe::AudioStream*, void* audioData,
                                        int32_t numFrames) override {
    auto* out = static_cast<float*>(audioData);
    while (numFrames > 0) {
      const int n = std::min<int32_t>(numFrames, kMaxChunk);
      cb_(out, n);
      out += static_cast<size_t>(n) * kChannels;
      numFrames -= n;
    }
    return oboe::DataCallbackResult::Continue;
  }

  // Called by Oboe (not on the audio thread) after a disconnect closed the
  // stream, e.g. headphones unplugged. Reopen happens on our worker thread.
  void onErrorAfterClose(oboe::AudioStream*, oboe::Result) override {
    std::lock_guard lk(mu_);
    if (closing_) return;
    reopenRequested_ = true;
    cv_.notify_all();
  }

 private:
  bool openStreamLocked() {
    for (auto sharing : {oboe::SharingMode::Exclusive, oboe::SharingMode::Shared}) {
      oboe::AudioStreamBuilder b;
      b.setDirection(oboe::Direction::Output)
          ->setPerformanceMode(oboe::PerformanceMode::LowLatency)
          ->setSharingMode(sharing)
          ->setFormat(oboe::AudioFormat::Float)
          ->setChannelCount(kChannels)
          ->setSampleRate(rate_)
          ->setSampleRateConversionQuality(oboe::SampleRateConversionQuality::Medium)
          ->setDataCallback(std::static_pointer_cast<oboe::AudioStreamDataCallback>(shared_from_this()))
          ->setErrorCallback(std::static_pointer_cast<oboe::AudioStreamErrorCallback>(shared_from_this()));
      std::shared_ptr<oboe::AudioStream> s;
      if (b.openStream(s) != oboe::Result::OK || !s) continue;
      s->setBufferSizeInFrames(2 * s->getFramesPerBurst());
      if (s->requestStart() != oboe::Result::OK) {
        s->close();
        continue;
      }
      bufferFrames_.store(s->getBufferSizeInFrames(), std::memory_order_relaxed);
      stream_ = std::move(s);
      return true;
    }
    return false;
  }

  void closeStreamLocked() {
    if (!stream_) return;
    stream_->requestStop();
    stream_->close();
    stream_.reset();
  }

  void reopenLoop() {
    std::unique_lock lk(mu_);
    for (;;) {
      cv_.wait(lk, [this] { return closing_ || reopenRequested_; });
      if (closing_) return;
      reopenRequested_ = false;
      closeStreamLocked();  // old stream is already closed by Oboe; release it
      if (openStreamLocked()) continue;  // same settings
      // One delayed retry, interruptible by close().
      if (cv_.wait_for(lk, kRetryDelay, [this] { return closing_; })) return;
      if (!openStreamLocked()) failed_.store(true, std::memory_order_release);
    }
  }

  std::mutex mu_;
  std::condition_variable cv_;
  std::thread worker_;  // touched only by the owning OboeDevice's thread
  std::shared_ptr<oboe::AudioStream> stream_;
  std::function<void(float*, int)> cb_;
  int rate_ = 48000;
  std::atomic<int> bufferFrames_{0};
  std::atomic<bool> failed_{false};
  bool closing_ = false;
  bool reopenRequested_ = false;
};

class OboeDevice final : public AudioDevice {
 public:
  ~OboeDevice() override { close(); }

  bool open(int rate, std::function<void(float*, int)> cb) override {
    if (open_) return true;
    // Fresh state per open: no joinable worker or stale stream carried over.
    state_ = std::make_shared<State>();
    open_ = state_->open(rate, std::move(cb));
    if (!open_) state_.reset();
    return open_;
  }

  void close() override {
    if (!state_) return;
    state_->close();
    state_.reset();
    open_ = false;
  }

  int bufferFrames() const override { return state_ ? state_->bufferFrames() : 0; }
  bool healthy() const override { return !state_ || state_->healthy(); }

 private:
  std::shared_ptr<State> state_;
  bool open_ = false;
};

}  // namespace

std::unique_ptr<AudioDevice> createOboeDevice() { return std::make_unique<OboeDevice>(); }

}  // namespace musian

#endif  // __ANDROID__
