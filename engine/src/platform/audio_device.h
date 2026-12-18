#pragma once

#include <functional>
#include <memory>

namespace musian {

// Output device abstraction. The callback runs on the audio thread.
// Contract: close() blocks until any in-flight callback has returned; no
// callback runs after close() returns.
class AudioDevice {
 public:
  virtual ~AudioDevice() = default;
  virtual bool open(int rate, std::function<void(float* interleaved, int frames)> cb) = 0;
  virtual void close() = 0;
  virtual int bufferFrames() const = 0;
  // False once the device lost its stream and could not recover (e.g. reopen
  // after a disconnect failed). TODO(ui): surface this to the user.
  virtual bool healthy() const { return true; }
};

#ifdef _WIN32
std::unique_ptr<AudioDevice> createWasapiDevice();  // platform/wasapi_device.cpp
#endif

// Returns the platform device, or nullptr when none exists (host builds).
inline std::unique_ptr<AudioDevice> createAudioDevice() {
#if defined(_WIN32)
  return createWasapiDevice();
#else
  return nullptr;
#endif
}

}  // namespace musian
