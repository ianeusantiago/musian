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
  explicit FakeMidiBackend(std::vector<MidiInInfo> devices = {{"keys", "Fake Keys"}, {"pads", "Fake Pads"}})
      : list(std::move(devices)) {}
  std::vector<MidiInInfo> devices() override {
    if (onDevices) onDevices();
    return list;
  }
  std::unique_ptr<MidiSource> open(const std::string& id, MidiSource::Callback cb, int* err) override {
    bool known = false;
    for (const auto& d : list) known = known || d.id == id;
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
  bool isOpen(const std::string& id) const { return open_.count(id) > 0; }
  void send(const std::string& id, int status, int d1, int d2, int64_t timeNs = 0) {
    const auto it = open_.find(id);
    if (it != open_.end() && it->second->healthy())
      it->second->cb(static_cast<uint8_t>(status), static_cast<uint8_t>(d1), static_cast<uint8_t>(d2), timeNs);
  }
  void unplug(const std::string& id) {
    std::erase_if(list, [&](const MidiInInfo& d) { return d.id == id; });
    if (const auto it = open_.find(id); it != open_.end()) it->second->ok.store(false, std::memory_order_release);
  }
  std::vector<MidiInInfo> list;
  bool busy = false;
  std::function<void()> onDevices;  // runs inside devices(), on its thread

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
