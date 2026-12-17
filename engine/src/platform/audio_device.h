#pragma once

#include <functional>
#include <memory>

namespace musian {

// Output device abstraction. The callback runs on the audio thread.
class AudioDevice {
 public:
  virtual ~AudioDevice() = default;
  virtual bool open(int rate, std::function<void(float* interleaved, int frames)> cb) = 0;
  virtual void close() = 0;
  virtual int bufferFrames() const = 0;
};

// Returns the platform device, or nullptr when none exists (host builds).
// Task 7 adds OboeDevice under __ANDROID__.
inline std::unique_ptr<AudioDevice> createAudioDevice() { return nullptr; }

}  // namespace musian
