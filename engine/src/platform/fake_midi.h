#pragma once
// MIDI backend for tests: no thread and no hardware, the test calls send()
// (acting as the MIDI thread).

#include <atomic>
#include <map>
#include <utility>

#include "platform/midi_in.h"

namespace musian {

class FakeMidiBackend final : public MidiInBackend {
 public:
  explicit FakeMidiBackend(std::vector<MidiInInfo> devices = {{"keys", "Fake Keys", {}}, {"pads", "Fake Pads", {}}})
      : list(std::move(devices)) {}
  std::vector<MidiInInfo> devices() override {
    if (onDevices) onDevices();
    return list;
  }
  std::unique_ptr<MidiSource> open(const MidiInInfo& want, MidiSource::Callback cb, int* err) override {
    const MidiInInfo* dev = nullptr;
    for (const auto& d : list)
      if (d.id == want.id) dev = &d;
    const bool known = dev != nullptr;
    const std::string id = known ? keyOf(*dev) : want.id;
    if (!known || busy) {
      *err = known ? kBusy : kMissing;
      return nullptr;
    }
    auto s = std::make_unique<Source>();
    s->owner = this;
    s->id = id;
    s->cb = std::move(cb);
    open_[id] = s.get();
    return s;
  }
  bool isOpen(const std::string& id) const {
    for (const auto& [key, s] : open_)
      if (isAt(key, id)) return true;
    return false;
  }
  void send(const std::string& id, int status, int d1, int d2, int64_t timeNs = 0) {
    for (const auto& [key, s] : open_)
      if (isAt(key, id) && s->healthy())
        s->cb(static_cast<uint8_t>(status), static_cast<uint8_t>(d1), static_cast<uint8_t>(d2), timeNs);
  }
  void unplug(const std::string& id) {
    std::erase_if(list, [&](const MidiInInfo& d) { return isAt(keyOf(d), id); });
    replug(id);
  }
  // Out and in again: still listed, but what was open is dead.
  void replug(const std::string& id) {
    for (const auto& [key, s] : open_)
      if (isAt(key, id)) s->ok.store(false, std::memory_order_release);
  }
  std::vector<MidiInInfo> list;
  bool busy = false;
  std::function<void()> onDevices;  // runs inside devices(), on its thread

  // send(), unplug() and replug() take a port (an id when it has none), or
  // "port|name" for one of several inputs on it.
  static std::string keyOf(const MidiInInfo& d) { return d.port.empty() ? d.id : d.port + "|" + d.name; }
  static bool isAt(const std::string& key, const std::string& id) {
    return key == id || key.compare(0, id.size() + 1, id + "|") == 0;
  }

 private:
  struct Source final : MidiSource {
    ~Source() override { close(); }
    void close() override {
      if (owner) owner->open_.erase(id);
      owner = nullptr;
    }
    bool healthy() const override { return ok.load(std::memory_order_acquire); }
    FakeMidiBackend* owner = nullptr;
    std::string id;
    Callback cb;
    std::atomic<bool> ok{true};
  };
  std::map<std::string, Source*> open_;
};

}  // namespace musian
