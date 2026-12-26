#pragma once

#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace musian {

enum class OutputMode {
  Shared = 0,      // mixed by Windows, any rate (converted)
  LowLatency = 1,  // mixed by Windows with a short period, at the device's rate only
  Exclusive = 2,   // the device for this app alone
};

// What the user asks for.
struct OutputConfig {
  std::string id;  // UTF-8 endpoint id; empty = the Windows default
  OutputMode mode = OutputMode::Shared;
  int bufferFrames = 0;  // 0 = the mode's default; else rounded to what the device offers
  bool operator==(const OutputConfig&) const = default;
};

// Why an output was refused (MUSIAN_OUTPUT_* in the C API).
struct OutputError {
  static constexpr int kBadArgs = -1;
  static constexpr int kMissing = -2;     // unplugged, disabled, or no device at all
  static constexpr int kInUse = -3;       // taken by another program
  static constexpr int kNotAllowed = -4;  // Windows forbids exclusive use of it
  static constexpr int kMode = -5;        // the device does not have this mode
  static constexpr int kRate = -6;        // not at the engine's sample rate in this mode
  static constexpr int kRecording = -7;   // a take is running
  static constexpr int kFailed = -8;
};

struct OutputDeviceInfo {
  std::string id, name;  // UTF-8
  bool isDefault = false;
  int mixRate = 0;  // rate Windows runs the device at, 0 unknown
};

// What is plugged in, to notice changes.
struct OutputsNow {
  std::string def;                             // endpoint id of the Windows default
  std::map<std::string, std::string> formats;  // endpoint id -> its format in Windows (opaque)
  bool operator==(const OutputsNow&) const = default;
};

// Buffer sizes (frames at the engine rate) of a device in one mode.
struct OutputCaps {
  int minFrames = 0, maxFrames = 0, stepFrames = 0, defaultFrames = 0;
  int rates = 0;  // engine rates that work: bits 0..3 = 44100, 48000, 88200, 96000
};

// Frames that wait ahead of what a callback renders, which is how late a take is:
// `chosen` as the user picks it, `granted` the size of the stream's buffer.
// Exclusive has two buffers of that size: one plays while the next is written,
// so a block waits for one of them, not for both.
inline int outputQueueFrames(OutputMode mode, int chosen, int granted) {
  if (mode == OutputMode::LowLatency) return 2 * chosen < granted ? 2 * chosen : granted;
  return granted;
}

// Output device abstraction. The callback runs on the audio thread.
// Contract: close() blocks until any in-flight callback has returned; no
// callback runs after close() returns.
class AudioDevice {
 public:
  using Callback = std::function<void(float* interleaved, int frames)>;
  virtual ~AudioDevice() = default;
  // The Windows default in shared mode.
  virtual bool open(int rate, Callback cb) = 0;
  // 0 or an OutputError. A device with no options opens as open() does.
  virtual int openWith(const OutputConfig&, int rate, Callback cb) {
    return open(rate, std::move(cb)) ? 0 : OutputError::kFailed;
  }
  virtual void close() = 0;
  // outputQueueFrames() of the stream (recordings are aligned with it).
  virtual int bufferFrames() const = 0;
  // Buffer size as the user chooses it (OutputConfig::bufferFrames), as granted.
  virtual int chosenFrames() const { return bufferFrames(); }
  // What a callback asks for at a time, once running.
  virtual int blockFrames() const { return chosenFrames(); }
  // Measured: frames from rendering a sample to hearing it; 0 = not measured yet.
  virtual int latencyFrames() const { return 0; }
  // False once the device lost its stream (unplugged, stalled).
  virtual bool healthy() const { return true; }
  // The endpoint of the open stream.
  virtual std::string deviceId() const { return {}; }
  virtual std::string deviceName() const { return {}; }

  // Questions about the machine; they need no open stream.
  virtual std::vector<OutputDeviceInfo> outputs() { return {}; }
  virtual std::string defaultId() { return {}; }  // empty: none / unknown
  virtual bool present(const std::string&) { return false; }
  // Nothing when it cannot be told now.
  virtual std::optional<OutputsNow> outputsNow() { return OutputsNow{defaultId(), {}}; }
  // The same without waiting: as of an earlier call, or nothing yet.
  virtual std::optional<OutputsNow> outputsLately() { return outputsNow(); }
  // 0 or the OutputError opening it would give, as far as can be told without
  // disturbing a running stream. `out` is filled as far as known either way.
  virtual int caps(const std::string& /*id*/, OutputMode, int /*rate*/, OutputCaps*) { return 0; }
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
