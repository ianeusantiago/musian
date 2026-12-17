// Oboe low-latency output device (Android only).
#ifdef __ANDROID__

#include <oboe/Oboe.h>

#include <algorithm>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>

#include "platform/audio_device.h"

namespace musian {
namespace {

constexpr int kChannels = 2;
constexpr int kMaxChunk = 4096;  // engine scratch size

class OboeDevice final : public AudioDevice,
                         public oboe::AudioStreamDataCallback,
                         public oboe::AudioStreamErrorCallback {
 public:
  ~OboeDevice() override { close(); }

  bool open(int rate, std::function<void(float*, int)> cb) override {
    std::unique_lock lk(mu_);
    if (stream_) return true;
    rate_ = rate;
    cb_ = std::move(cb);
    closing_ = false;
    reopenRequested_ = false;
    if (!openStreamLocked()) {
      cb_ = nullptr;
      return false;
    }
    worker_ = std::thread([this] { reopenLoop(); });
    return true;
  }

  // Blocks until any in-flight callback has returned: Oboe's requestStop()
  // waits for the stream to stop and close() joins the callback thread, so no
  // callback runs after this returns.
  void close() override {
    {
      std::lock_guard lk(mu_);
      closing_ = true;
    }
    cv_.notify_all();
    if (worker_.joinable()) worker_.join();  // no reopen can race with us now
    std::lock_guard lk(mu_);
    closeStreamLocked();
    cb_ = nullptr;
  }

  int bufferFrames() const override { return bufferFrames_; }

  // Audio thread: real-time safe (no alloc, lock or log).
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
    {
      std::lock_guard lk(mu_);
      if (closing_) return;
      reopenRequested_ = true;
    }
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
          ->setDataCallback(this)
          ->setErrorCallback(this);
      std::shared_ptr<oboe::AudioStream> s;
      if (b.openStream(s) != oboe::Result::OK || !s) continue;
      s->setBufferSizeInFrames(2 * s->getFramesPerBurst());
      if (s->requestStart() != oboe::Result::OK) {
        s->close();
        continue;
      }
      bufferFrames_ = s->getBufferSizeInFrames();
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
      openStreamLocked();   // same settings; failure leaves the device silent
    }
  }

  std::mutex mu_;
  std::condition_variable cv_;
  std::thread worker_;
  std::shared_ptr<oboe::AudioStream> stream_;
  std::function<void(float*, int)> cb_;
  int rate_ = 48000;
  int bufferFrames_ = 0;
  bool closing_ = false;
  bool reopenRequested_ = false;
};

}  // namespace

std::unique_ptr<AudioDevice> createOboeDevice() { return std::make_unique<OboeDevice>(); }

}  // namespace musian

#endif  // __ANDROID__
