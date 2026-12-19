#pragma once

#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace musian {

struct InputDeviceInfo {
  std::string id;    // UTF-8 endpoint id (stable across runs)
  std::string name;  // UTF-8 friendly name
  int channels = 0;
  bool isDefault = false;
};

// One running capture stream. The callback runs on the source's own thread
// (the capture thread) with float interleaved frames at the source format.
// Contract: close() blocks until any in-flight callback has returned.
class CaptureSource {
 public:
  // glitch: the device reported a discontinuity (lost data) before this packet.
  using Callback = std::function<void(const float* interleaved, int frames, int channels, int rate, bool glitch)>;
  virtual ~CaptureSource() = default;
  virtual void close() = 0;
  virtual int sampleRate() const = 0;
  virtual int channels() const = 0;
  virtual int latencyFrames() const = 0;  // input latency at the source rate
  virtual bool healthy() const = 0;       // false once the stream is lost (unplugged); any thread
};

class CaptureBackend {
 public:
  static constexpr int kMissing = -2;
  static constexpr int kDenied = -3;
  static constexpr int kFailed = -4;
  virtual ~CaptureBackend() = default;
  virtual std::vector<InputDeviceInfo> devices() = 0;
  // Opens and starts the endpoint; nullptr with *err = kMissing/kDenied/kFailed.
  virtual std::unique_ptr<CaptureSource> open(const std::string& id, CaptureSource::Callback cb, int* err) = 0;
};

#ifdef _WIN32
std::unique_ptr<CaptureBackend> createWasapiCaptureBackend();  // platform/wasapi_capture.cpp
#endif

inline std::unique_ptr<CaptureBackend> createCaptureBackend() {
#if defined(_WIN32)
  return createWasapiCaptureBackend();
#else
  return nullptr;
#endif
}

}  // namespace musian
