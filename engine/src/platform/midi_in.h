#pragma once

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace musian {

struct MidiInInfo {
  std::string id;    // UTF-8, stable across runs: the name, "#2".. for its namesakes
  std::string name;  // UTF-8
  std::string port;  // what it is plugged into; empty = unknown. Ids of namesakes move, this does not
};

// One open MIDI input. The callback runs on the source's own thread (never two
// at once) with one channel message and the time it arrived (steady clock, ns).
// Contract: close() blocks until any in-flight callback has returned; no
// callback runs after it.
class MidiSource {
 public:
  using Callback = std::function<void(uint8_t status, uint8_t data1, uint8_t data2, int64_t timeNs)>;
  virtual ~MidiSource() = default;
  virtual void close() = 0;
  virtual bool healthy() const = 0;  // false once unplugged; any thread
};

class MidiInBackend {
 public:
  static constexpr int kMissing = -2;
  static constexpr int kBusy = -3;  // another program holds it
  static constexpr int kFailed = -4;
  virtual ~MidiInBackend() = default;
  // Reads the devices again; open sources that left turn unhealthy.
  virtual std::vector<MidiInInfo> devices() = 0;
  // Opens and starts; nullptr with *err. The backend outlives its sources.
  virtual std::unique_ptr<MidiSource> open(const MidiInInfo& device, MidiSource::Callback cb, int* err) = 0;
};

#ifdef _WIN32
std::unique_ptr<MidiInBackend> createWinmmMidiBackend();  // platform/winmm_midi.cpp
#endif

inline std::unique_ptr<MidiInBackend> createMidiInBackend() {
#if defined(_WIN32)
  return createWinmmMidiBackend();
#else
  return nullptr;
#endif
}

}  // namespace musian
