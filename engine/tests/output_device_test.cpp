// Choosing the audio output (plan 29): the engine over fake devices behind the
// device factory. No real hardware: see wasapi_device_test.cpp for that.
#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <filesystem>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

#include "engine.h"
#include "io/audio_file.h"
#include "musian/musian_engine.h"
#include "platform/fake_capture.h"
#include "platform/output_format.h"
#include "test_dir.h"

namespace fs = std::filesystem;
using musian::AudioDevice;
using musian::Engine;
using musian::OutputCaps;
using musian::OutputConfig;
using musian::OutputDeviceInfo;
using musian::OutputError;
using musian::OutputInfo;
using musian::OutputMode;

namespace {
constexpr int kRate = 48000;
constexpr int kBlock = 480;

class FakeOutput;

// The machine: its endpoints, what they refuse, and the streams now open.
struct World {
  struct Endpoint {
    std::string name;
    bool present = true;
    std::map<OutputMode, int> refuse;  // error of open() in a mode
    bool hiddenRefusal = false;        // caps() does not tell about it
    std::map<OutputMode, int> dies;    // blocks a stream in a mode lives for
    int format = 0;
  };
  std::map<std::string, Endpoint> ends{{"speakers", {"Alto-falantes", true, {}, false, {}, 0}},
                                       {"usb", {"Placa USB", true, {}, false, {}, 0}}};
  std::string def = "speakers";
  std::function<std::string()> askDefault;  // in place of def, for defaultId()
  bool blockOnClose = false;                // a callback was in flight at close()
  bool capsSizes = true;                    // caps() knows sizes of a device in use
  std::vector<FakeOutput*> live;
  std::vector<std::string> log;  // "open id mode frames", "refuse id mode", "close id"
  int maxLive = 0;

  Engine::DeviceFactory factory();
  void unplug(const std::string& id);
  void plug(const std::string& id) { ends[id].present = true; }
  FakeOutput* on(const std::string& id) const;
  int count(const std::string& prefix) const {
    return static_cast<int>(std::count_if(log.begin(), log.end(), [&](const std::string& s) { return s.rfind(prefix, 0) == 0; }));
  }
  // Every open stream asks for a block, as its own thread would; the peak heard.
  float pump(int blocks = 1);
};

class FakeOutput final : public AudioDevice {
 public:
  explicit FakeOutput(World& w) : w_(w) {}
  ~FakeOutput() override { FakeOutput::close(); }
  bool open(int rate, Callback cb) override { return openWith({}, rate, std::move(cb)) == 0; }
  int openWith(const OutputConfig& c, int, Callback cb) override {
    id_ = c.id.empty() ? w_.def : c.id;
    const auto it = w_.ends.find(id_);
    const std::string what = id_ + " " + std::to_string(static_cast<int>(c.mode));
    int r = it == w_.ends.end() || !it->second.present ? OutputError::kMissing : 0;
    if (!r && it->second.refuse.count(c.mode)) r = it->second.refuse.at(c.mode);
    if (r) {
      w_.log.push_back("refuse " + what);
      return r;
    }
    frames_ = c.bufferFrames ? c.bufferFrames : 1056;
    mode_ = c.mode;
    w_.log.push_back("open " + what + " " + std::to_string(c.bufferFrames));
    cb_ = std::move(cb);
    std::vector<float> pre(static_cast<size_t>(frames_) * 2);
    cb_(pre.data(), frames_);  // the prefill of a real device
    w_.live.push_back(this);
    w_.maxLive = std::max(w_.maxLive, static_cast<int>(w_.live.size()));
    return 0;
  }
  void close() override {
    if (!cb_) return;
    if (w_.blockOnClose && healthy_) block();
    cb_ = nullptr;
    w_.live.erase(std::find(w_.live.begin(), w_.live.end(), this));
    w_.log.push_back("close " + id_);
  }
  int bufferFrames() const override { return musian::outputQueueFrames(mode_, frames_, mode_ == OutputMode::LowLatency ? 3 * frames_ : frames_); }
  int chosenFrames() const override { return frames_; }
  int blockFrames() const override { return mode_ == OutputMode::Shared ? kBlock : frames_; }
  int latencyFrames() const override { return frames_ + 100; }
  bool healthy() const override { return healthy_; }
  std::string deviceId() const override { return id_; }
  std::string deviceName() const override { return w_.ends.at(id_).name; }
  std::vector<OutputDeviceInfo> outputs() override {
    std::vector<OutputDeviceInfo> v;
    for (const auto& [id, e] : w_.ends)
      if (e.present) v.push_back({id, e.name, id == w_.def, 44100});
    return v;
  }
  std::string defaultId() override { return w_.askDefault ? w_.askDefault() : w_.def; }
  bool present(const std::string& id) override { return w_.ends.count(id) && w_.ends[id].present; }
  std::string fingerprint() override {
    std::string s = w_.def;
    for (const auto& [id, e] : w_.ends)
      if (e.present) s += "|" + id + std::to_string(e.format);
    return s;
  }
  int caps(const std::string& id, OutputMode mode, int, OutputCaps* out) override {
    const std::string i = id.empty() ? w_.def : id;
    if (!present(i)) return OutputError::kMissing;
    const auto& e = w_.ends[i];
    *out = {128, 480, 32, 480, 2};
    if (const FakeOutput* d = w_.on(i); d && d->mode_ == OutputMode::Exclusive) {
      if (!w_.capsSizes) *out = {};
      return OutputError::kInUse;
    }
    return e.refuse.count(mode) && !e.hiddenRefusal ? e.refuse.at(mode) : 0;
  }

  float block() {
    const auto& dies = w_.ends[id_].dies;
    if (const auto it = dies.find(mode_); it != dies.end() && blocks_++ >= it->second) healthy_ = false;
    std::vector<float> o(kBlock * 2);
    if (healthy_ && cb_) cb_(o.data(), kBlock);
    float p = 0;
    for (float x : o) p = std::max(p, std::fabs(x));
    return p;
  }
  void die() { healthy_ = false; }

 private:
  World& w_;
  Callback cb_;
  std::string id_;
  OutputMode mode_ = OutputMode::Shared;
  int frames_ = 0, blocks_ = 0;
  bool healthy_ = true;
};

Engine::DeviceFactory World::factory() {
  return [this] { return std::make_unique<FakeOutput>(*this); };
}
void World::unplug(const std::string& id) {
  ends[id].present = false;
  if (def == id) {
    def.clear();
    for (const auto& [other, e] : ends)
      if (e.present) def = other;
  }
  for (FakeOutput* d : live)
    if (d->deviceId() == id) d->die();
}
FakeOutput* World::on(const std::string& id) const {
  for (FakeOutput* d : live)
    if (d->deviceId() == id) return d;
  return nullptr;
}
float World::pump(int blocks) {
  float p = 0;
  for (int i = 0; i < blocks; ++i)
    for (FakeOutput* d : std::vector<FakeOutput*>(live)) p = std::max(p, d->block());
  return p;
}

OutputConfig cfg(const std::string& id, OutputMode m = OutputMode::Shared, int frames = 0) { return {id, m, frames}; }

std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
}  // namespace

TEST(OutputDevice, ListsTheOutputs) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.outputDeviceCount(), 2);
  OutputDeviceInfo d;
  ASSERT_EQ(e.outputDeviceInfo(0, &d), 0);
  EXPECT_EQ(d.id, "speakers");
  EXPECT_EQ(d.name, "Alto-falantes");
  EXPECT_TRUE(d.isDefault);
  EXPECT_EQ(d.mixRate, 44100);
  ASSERT_EQ(e.outputDeviceInfo(1, &d), 0);
  EXPECT_FALSE(d.isDefault);
  EXPECT_EQ(e.outputDeviceInfo(2, &d), -1);
  EXPECT_EQ(e.outputDeviceInfo(-1, &d), -1);
  EXPECT_TRUE(w.log.empty());  // nothing was opened to list

  OutputCaps c;
  w.ends["usb"].refuse[OutputMode::Exclusive] = OutputError::kRate;
  EXPECT_EQ(e.outputCaps("usb", OutputMode::Shared, &c), 0);
  EXPECT_EQ(c.minFrames, 128);
  EXPECT_EQ(e.outputCaps("usb", OutputMode::Exclusive, &c), OutputError::kRate);
  EXPECT_EQ(e.outputCaps("gone", OutputMode::Shared, &c), OutputError::kMissing);
}

TEST(OutputDevice, StartsOnTheWindowsDefaultAsBefore) {
  World w;
  Engine e(kRate, w.factory());
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kStopped);
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(w.log, std::vector<std::string>{"open speakers 0 0"});
  const OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kRunning);
  EXPECT_EQ(i.reason, 0);
  EXPECT_EQ(i.id, "speakers");
  EXPECT_EQ(i.name, "Alto-falantes");
  EXPECT_EQ(i.bufferFrames, 1056);
  EXPECT_EQ(i.latencyFrames, 1156);
  e.stopDevice();
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kStopped);
  EXPECT_EQ(e.pollOutput(), 0);  // stopped on purpose: stays so
  EXPECT_TRUE(w.live.empty());
}

TEST(OutputDevice, ChoiceMadeWhileStoppedIsUsedAtStart) {
  World w;
  Engine e(kRate, w.factory());
  EXPECT_EQ(e.setOutput(cfg("usb", OutputMode::LowLatency, 128)), 0);
  EXPECT_TRUE(w.log.empty());
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(w.log, std::vector<std::string>{"open usb 1 128"});
  const OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.mode, OutputMode::LowLatency);
  EXPECT_EQ(i.bufferFrames, 128);
  EXPECT_EQ(i.latencyFrames, 228);
}

TEST(OutputDevice, AnotherDeviceOpensBeforeTheOldOneCloses) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  w.log.clear();
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  EXPECT_EQ(w.log, (std::vector<std::string>{"open usb 0 0", "close speakers"}));
  EXPECT_EQ(w.live.size(), 1u);
  EXPECT_TRUE(e.deviceRunning());
}

TEST(OutputDevice, TheSameDeviceClosesFirst) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  w.log.clear();
  ASSERT_EQ(e.setOutput(cfg("speakers", OutputMode::Exclusive, 256)), 0);
  EXPECT_EQ(w.log, (std::vector<std::string>{"close speakers", "open speakers 2 256"}));
  EXPECT_EQ(w.maxLive, 1);
  w.log.clear();
  EXPECT_EQ(e.setOutput(cfg("speakers", OutputMode::Exclusive, 256)), 0);  // nothing to change
  EXPECT_TRUE(w.log.empty());
}

TEST(OutputDevice, OurOwnExclusiveStreamIsNoObstacle) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 256)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  OutputCaps c;
  EXPECT_EQ(e.outputCaps("usb", OutputMode::Shared, &c), 0);
  EXPECT_EQ(c.minFrames, 128);
  EXPECT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 512)), 0);
  EXPECT_EQ(e.setOutput(cfg("usb")), 0);
  EXPECT_EQ(e.outputInfo().mode, OutputMode::Shared);
}

TEST(OutputDevice, NamingTheDefaultDeviceDoesNotReopenIt) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  w.log.clear();
  EXPECT_EQ(e.setOutput(cfg("speakers")), 0);
  EXPECT_TRUE(w.log.empty());
  w.def = "usb";
  EXPECT_EQ(e.pollOutput(), 0);  // chosen by name: does not follow the default
  EXPECT_EQ(e.outputInfo().id, "speakers");
}

TEST(OutputDevice, ARefusalKeepsTheOldDevice) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  FakeOutput* const before = w.on("speakers");
  w.log.clear();
  EXPECT_EQ(e.setOutput(cfg("gone")), OutputError::kMissing);
  w.ends["usb"].refuse[OutputMode::Exclusive] = OutputError::kInUse;
  EXPECT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive)), OutputError::kInUse);
  w.ends["speakers"].refuse[OutputMode::LowLatency] = OutputError::kRate;
  EXPECT_EQ(e.setOutput(cfg("speakers", OutputMode::LowLatency)), OutputError::kRate);
  EXPECT_EQ(e.setOutput(cfg("usb", OutputMode::Shared, -1)), OutputError::kBadArgs);
  EXPECT_EQ(e.setOutput(cfg("usb", static_cast<OutputMode>(3))), OutputError::kBadArgs);
  EXPECT_EQ(w.on("speakers"), before);  // never stopped
  EXPECT_EQ(w.count("close"), 0);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  // The refused choices are forgotten: a restart goes to the old one.
  e.stopDevice();
  w.log.clear();
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(w.log, std::vector<std::string>{"open speakers 0 0"});
}

TEST(OutputDevice, ARefusalFoundOnlyWhenOpeningBringsTheOldOneBack) {
  World w;
  w.ends["speakers"].refuse[OutputMode::Exclusive] = OutputError::kNotAllowed;
  w.ends["speakers"].hiddenRefusal = true;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("speakers", OutputMode::LowLatency, 128)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(e.setOutput(cfg("speakers", OutputMode::Exclusive)), OutputError::kNotAllowed);
  const OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kRunning);
  EXPECT_EQ(i.mode, OutputMode::LowLatency);
  EXPECT_EQ(i.bufferFrames, 128);
  EXPECT_TRUE(e.deviceHealthy());
}

TEST(OutputDevice, LostDeviceIsReplacedAndComesBack) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::LowLatency, 128)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(e.pollOutput(), 0);
  w.unplug("usb");
  EXPECT_FALSE(e.deviceHealthy());
  EXPECT_EQ(e.pollOutput(), 1);
  OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kSubstitute);
  EXPECT_EQ(i.reason, OutputError::kMissing);
  EXPECT_EQ(i.id, "speakers");
  EXPECT_EQ(i.mode, OutputMode::Shared);
  EXPECT_TRUE(e.deviceHealthy());
  for (int k = 0; k < 50; ++k) EXPECT_EQ(e.pollOutput(), 0);
  w.plug("usb");
  EXPECT_EQ(e.pollOutput(), 1);
  i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kRunning);
  EXPECT_EQ(i.reason, 0);
  EXPECT_EQ(i.id, "usb");
  EXPECT_EQ(i.mode, OutputMode::LowLatency);
  EXPECT_EQ(w.live.size(), 1u);
}

TEST(OutputDevice, ChosenDeviceMissingAtStart) {
  World w;
  w.unplug("usb");
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);  // the app's saved choice
  ASSERT_EQ(e.startDevice(), 0);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kSubstitute);
  EXPECT_EQ(e.outputInfo().id, "speakers");
  w.plug("usb");
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_EQ(e.outputInfo().id, "usb");
}

TEST(OutputDevice, ModeRefusedAtStartFallsBackToSharedOnTheSameDevice) {
  World w;
  w.ends["usb"].refuse[OutputMode::Exclusive] = OutputError::kInUse;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 128)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  const OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kSubstitute);
  EXPECT_EQ(i.reason, OutputError::kInUse);
  EXPECT_EQ(i.id, "usb");
  EXPECT_EQ(i.mode, OutputMode::Shared);
  w.log.clear();
  for (int k = 0; k < 100; ++k) EXPECT_EQ(e.pollOutput(), 0);
  EXPECT_TRUE(w.log.empty());  // the sound is never cut to try again
}

TEST(OutputDevice, AReturnedDeviceThatRefusesIsNotTriedAtEveryPoll) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  ASSERT_EQ(e.startDevice(), 0);
  w.unplug("usb");
  ASSERT_EQ(e.pollOutput(), 1);
  w.ends["usb"].refuse[OutputMode::Shared] = OutputError::kFailed;
  w.plug("usb");
  w.log.clear();
  for (int k = 0; k < 100; ++k) EXPECT_EQ(e.pollOutput(), 0);
  EXPECT_GE(w.count("refuse usb"), 3);
  EXPECT_LE(w.count("refuse usb"), 10);
  EXPECT_EQ(w.count("close"), 0);
  w.ends["usb"].refuse.clear();
  int changed = 0;
  for (int k = 0; k < 40; ++k) changed += e.pollOutput();
  EXPECT_EQ(changed, 1);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
}

TEST(OutputDevice, NoDeviceAtAllThenOneAppears) {
  World w;
  w.unplug("usb");
  w.unplug("speakers");
  Engine e(kRate, w.factory());
  EXPECT_EQ(e.startDevice(), -2);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kLost);
  EXPECT_EQ(e.outputInfo().reason, OutputError::kMissing);
  EXPECT_FALSE(e.deviceRunning());
  EXPECT_EQ(e.pollOutput(), 0);
  e.play();  // the app keeps working
  w.plug("speakers");
  w.def = "speakers";
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  w.pump(2);
  EXPECT_GT(e.position(), 0);
  w.unplug("speakers");
  EXPECT_EQ(e.pollOutput(), 1);  // lost: the state changed
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kLost);
  EXPECT_EQ(e.pollOutput(), 0);
  EXPECT_EQ(e.setOutput(cfg("usb")), OutputError::kMissing);
}

TEST(OutputDevice, FollowsTheWindowsDefault) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  w.log.clear();
  w.def = "usb";
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_EQ(w.log, (std::vector<std::string>{"open usb 0 0", "close speakers"}));
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  EXPECT_EQ(e.pollOutput(), 0);
  // A mode the new default refuses: shared there, not the old device.
  ASSERT_EQ(e.setOutput(cfg("", OutputMode::Exclusive, 256)), 0);
  w.ends["speakers"].refuse[OutputMode::Exclusive] = OutputError::kMode;
  w.def = "speakers";
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kSubstitute);
  EXPECT_EQ(e.outputInfo().reason, OutputError::kMode);
  EXPECT_EQ(e.outputInfo().id, "speakers");
  EXPECT_EQ(e.pollOutput(), 0);
  w.def = "usb";  // and back: the choice works again
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  EXPECT_EQ(e.outputInfo().mode, OutputMode::Exclusive);
}

TEST(OutputDevice, ChangingWhilePlayingGoesOnFromTheSameFrame) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  e.play();
  w.pump(10);
  const int64_t at = e.position();
  ASSERT_GT(at, 0);
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  EXPECT_EQ(e.position(), at);  // the muted prefill of the new device rendered nothing
  w.pump(1);
  EXPECT_EQ(e.position(), at + kBlock);  // one renderer
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::LowLatency, 128)), 0);
  EXPECT_EQ(e.position(), at + kBlock + 128);  // the only device: its prefill plays
}

TEST(OutputDevice, NoStuckNoteAcrossAChange) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  const int ch = e.addSynthChannel();
  ASSERT_GT(ch, 0);
  w.pump(2);
  ASSERT_EQ(e.previewNote(ch, 60, 1.f), 0);
  ASSERT_GT(w.pump(4), 0.f);
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  ASSERT_EQ(e.setOutput(cfg("speakers", OutputMode::Exclusive, 256)), 0);
  w.pump(10 * kRate / kBlock);
  EXPECT_LT(w.pump(10), 1e-4f);
}

namespace {
struct RecordRig {
  explicit RecordRig(World& w, const std::string& name) : e(kRate, w.factory()), dir(processTempDir() / "output" / name) {
    fs::create_directories(dir);
    auto b = std::make_unique<musian::FakeCaptureBackend>(kRate, 1, 0);
    mic = b.get();
    e.setCaptureBackend(std::move(b));
    e.setRecordFolder(u8(dir));
    const std::string id = "fake-1";
    EXPECT_EQ(e.insertSetInput(1, &id, 0), 0);
    e.insertArm(1, true);
    e.recordSet(true, false);
  }
  void run(World& w, int blocks) {
    for (int i = 0; i < blocks; ++i) {
      if (mic->last) mic->last->feed(kBlock);
      w.pump();
    }
  }
  std::string finish(World& w) {
    e.stop();
    const auto t0 = std::chrono::steady_clock::now();
    std::string t;
    while (t.empty() && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(20)) {
      run(w, 1);
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
      t = e.recordTakes(100000);
    }
    return t;
  }
  Engine e;
  fs::path dir;
  musian::FakeCaptureBackend* mic = nullptr;
};
int64_t takeFrames(const std::string& line) {
  const size_t a = line.find('|') + 1;
  const auto r = musian::loadAudioFile(line.substr(a, line.find('|', a) - a), kRate);
  return r.buffer ? r.buffer->frames : -1;
}
}  // namespace

TEST(OutputDevice, RecordingRefusesAChangeAndKeepsTheTake) {
  World w;
  RecordRig r(w, "refuse");
  ASSERT_EQ(r.e.startDevice(), 0);
  r.run(w, 5);
  r.e.play();
  r.run(w, 50);
  ASSERT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
  w.log.clear();
  EXPECT_EQ(r.e.setOutput(cfg("usb")), OutputError::kRecording);
  w.def = "usb";
  EXPECT_EQ(r.e.pollOutput(), 0);  // the default is followed after the take
  EXPECT_TRUE(w.log.empty());
  r.run(w, 50);
  const std::string take = r.finish(w);
  ASSERT_FALSE(take.empty());
  EXPECT_GE(takeFrames(take), 100 * kBlock);
  EXPECT_EQ(r.e.pollOutput(), 1);
  EXPECT_EQ(r.e.setOutput(cfg("speakers")), 0);
}

TEST(OutputDevice, LosingTheDeviceWhileRecordingKeepsTheTake) {
  World w;
  RecordRig r(w, "lost");
  ASSERT_EQ(r.e.setOutput(cfg("usb")), 0);
  ASSERT_EQ(r.e.startDevice(), 0);
  r.run(w, 5);
  r.e.play();
  r.run(w, 50);
  ASSERT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
  w.unplug("usb");
  EXPECT_EQ(r.e.pollOutput(), 1);
  EXPECT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
  w.plug("usb");
  EXPECT_EQ(r.e.pollOutput(), 0);  // comes back after the take
  r.run(w, 50);
  const std::string take = r.finish(w);
  ASSERT_FALSE(take.empty());
  EXPECT_GE(takeFrames(take), 95 * kBlock);
  EXPECT_EQ(r.e.pollOutput(), 1);
  EXPECT_EQ(r.e.outputInfo().id, "usb");
}

TEST(OutputDevice, ADeadOutputNeverBlocksTheChoiceBecauseOfAnArmedPass) {
  World w;
  RecordRig r(w, "dead");
  ASSERT_EQ(r.e.startDevice(), 0);
  w.unplug("speakers");
  r.e.play();  // the pass waits for a render that never comes
  EXPECT_EQ(r.e.setOutput(cfg("usb")), 0);
  r.run(w, 20);
  EXPECT_FALSE(r.finish(w).empty());
}

// I1: a driver that takes the stream and never plays it.
TEST(OutputDevice, AModeThatDiesAfterOpeningGivesWayToShared) {
  World w;
  w.ends["usb"].dies[OutputMode::Exclusive] = 0;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 256)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  for (int i = 0; i < 5; ++i) {
    w.pump();
    e.pollOutput();
  }
  EXPECT_LE(w.count("open usb 2"), 2);
  OutputInfo i = e.outputInfo();
  EXPECT_EQ(i.state, OutputInfo::kSubstitute);
  EXPECT_EQ(i.reason, OutputError::kFailed);
  EXPECT_EQ(i.id, "usb");
  EXPECT_EQ(i.mode, OutputMode::Shared);
  w.log.clear();
  for (int k = 0; k < 200; ++k) {
    w.pump();
    EXPECT_EQ(e.pollOutput(), 0);
  }
  EXPECT_TRUE(w.log.empty());  // the substitute is not cut for it
  // Chosen again by hand, it gets its chance.
  w.ends["usb"].dies.clear();
  EXPECT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 256)), 0);
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  EXPECT_EQ(e.outputInfo().reason, 0);  // nor does the old reason stay
}

// Losing outputs, as a table. A script is a list of words:
//   -usb +usb     unplug, plug            def:usb   it is the Windows default
//   !usb          its stream dies         ~usb      ... because its format changed
//   stall:usb:2   streams in that mode never play     refuse:usb:0  nor open
//   ok:usb        it works again          steady    2 s of sound
//   =usb:2        after one poll this plays; =none: nothing does
//   keep:usb:0:N  N polls: this plays after each and nothing is opened
//   asks:         asks for the same choice again
struct LossRow {
  const char* name;
  OutputConfig wish;
  const char* script;
};
class OutputLoss : public ::testing::TestWithParam<LossRow> {};

TEST_P(OutputLoss, SomethingPlaysWhileAnythingCan) {
  World w;
  w.ends["hdmi"] = {"Monitor", false, {}, false, {}, 0};
  w.ends["dock"] = {"Dock", false, {}, false, {}, 0};
  Engine e(kRate, w.factory());
  bool started = false;
  auto playing = [&] {
    const OutputInfo i = e.outputInfo();
    return i.id.empty() ? std::string("none") : i.id + ":" + std::to_string(static_cast<int>(i.mode));
  };
  std::istringstream in(GetParam().script);
  std::string t;
  for (int at = 0; in >> t; ++at) {
    SCOPED_TRACE(std::to_string(at) + " " + t);
    std::vector<std::string> f;
    std::istringstream parts(t);
    for (std::string x; std::getline(parts, x, ':');) f.push_back(x);
    const std::string id = t.substr(1);
    if (!started && (t[0] == '=' || f[0] == "steady")) {
      started = true;
      ASSERT_EQ(e.setOutput(GetParam().wish), 0);
      e.startDevice();
    }
    if (f[0] == "def") {
      w.def = f.size() > 1 ? f[1] : "";
    } else if (f[0] == "stall") {
      w.ends[f[1]].dies[static_cast<OutputMode>(std::stoi(f[2]))] = 0;
    } else if (f[0] == "refuse") {
      w.ends[f[1]].refuse[static_cast<OutputMode>(std::stoi(f[2]))] = OutputError::kInUse;
    } else if (f[0] == "ok") {
      w.ends[f[1]].refuse.clear();
      w.ends[f[1]].dies.clear();
    } else if (f[0] == "steady") {
      w.pump(2 * kRate / kBlock);
    } else if (f[0] == "asks") {
      e.setOutput(GetParam().wish);
    } else if (f[0] == "keep") {
      const int opens = w.count("open");
      for (int k = 0; k < std::stoi(f[3]); ++k) {
        w.pump();
        e.pollOutput();
        ASSERT_EQ(playing(), f[1] + ":" + f[2]) << "poll " << k;
      }
      ASSERT_EQ(w.count("open"), opens);
    } else if (t[0] == '-') {
      w.unplug(id);
    } else if (t[0] == '+') {
      w.plug(id);
    } else if (t[0] == '!' || t[0] == '~') {
      if (t[0] == '~') ++w.ends[id].format;
      ASSERT_NE(w.on(id), nullptr);
      w.on(id)->die();
    } else {
      e.pollOutput();
      ASSERT_EQ(playing(), id);
      w.pump();
    }
  }
  EXPECT_LE(w.live.size(), 1u);
}

INSTANTIATE_TEST_SUITE_P(
    Table, OutputLoss,
    ::testing::Values(
        LossRow{"DockLostTwice", cfg(""), "+dock def:dock =dock:0 -dock def:speakers =speakers:0 +dock def:dock =dock:0 -dock def:speakers =speakers:0"},
        LossRow{"DefaultChangesFormatOften", cfg(""), "=speakers:0 ~speakers =speakers:0 ~speakers =speakers:0 ~speakers =speakers:0"},
        LossRow{"ExclusiveChangesFormatOften", cfg("usb", OutputMode::Exclusive, 256), "=usb:2 ~usb =usb:2 ~usb =usb:2 ~usb =usb:2"},
        LossRow{"ExclusiveInvalidatedAfterPlaying", cfg("usb", OutputMode::Exclusive, 256), "steady !usb =usb:2 steady !usb =usb:2 steady !usb =usb:2"},
        LossRow{"ChosenUnpluggedOften", cfg("usb", OutputMode::Exclusive, 256),
                "=usb:2 -usb =speakers:0 +usb =usb:2 -usb =speakers:0 +usb =usb:2 -usb =speakers:0 +usb =usb:2"},
        LossRow{"ExclusiveThatStalls", cfg("usb", OutputMode::Exclusive, 256),
                "stall:usb:2 steady =usb:2 =usb:0 keep:usb:0:300 ok:usb keep:usb:0:300 +hdmi =usb:2"},
        LossRow{"ExclusiveThatStallsAskedAgain", cfg("usb", OutputMode::Exclusive, 256),
                "stall:usb:2 steady =usb:2 =usb:0 keep:usb:0:50 ok:usb asks: keep:usb:2:5"},
        LossRow{"ChosenThatStalls", cfg("usb"), "stall:usb:0 steady =usb:0 =speakers:0 keep:speakers:0:300 ok:usb +hdmi =usb:0"},
        LossRow{"ChosenInUseThenTheSubstituteGoes", cfg("usb"),
                "refuse:usb:0 =speakers:0 keep:speakers:0:100 -speakers +hdmi def:hdmi =hdmi:0"},
        LossRow{"NothingThenPlugged", cfg("usb"), "refuse:usb:0 =speakers:0 keep:speakers:0:100 -speakers def: =none =none +hdmi def:hdmi =hdmi:0"},
        LossRow{"OnlyOneInUseByAnotherProgram", cfg(""), "-usb refuse:speakers:0 =none =none =none =none =none =none ok:speakers =speakers:0"},
        LossRow{"DefaultThatStalls", cfg(""), "stall:speakers:0 steady =speakers:0 =usb:0"},
        LossRow{"DefaultInvalidatedOnce", cfg(""), "=speakers:0 !speakers =speakers:0 keep:speakers:0:20"}),
    [](const auto& i) { return std::string(i.param.name); });

// A default that stalls once in a while comes back by itself.
TEST(OutputDevice, TheDefaultIsRetriedMoreAndMoreRarely) {
  World w;
  w.ends["speakers"].dies[OutputMode::Shared] = 0;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  std::vector<int> tries;
  for (int k = 0; k < 400; ++k) {
    const int before = w.count("open speakers");
    w.pump();
    e.pollOutput();
    if (w.count("open speakers") > before) tries.push_back(k);
  }
  ASSERT_GE(tries.size(), 5u);
  EXPECT_LE(tries.size(), 14u);
  EXPECT_GE(tries.back() - tries[tries.size() - 2], 55);
  w.ends["speakers"].dies.clear();
  for (int k = 0; k < 70; ++k) {
    w.pump();
    e.pollOutput();
  }
  EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning);
  EXPECT_EQ(e.outputInfo().id, "speakers");
}

// N2: what is monitored must not be later than the output needs.
TEST(OutputDevice, MonitoringLatencyInBothOpeningOrders) {
  int target[2] = {};
  for (int order = 0; order < 2; ++order) {
    World w;
    Engine e(kRate, w.factory());
    auto b = std::make_unique<musian::FakeCaptureBackend>(kRate, 1, 0);
    musian::FakeCaptureBackend* mic = b.get();
    e.setCaptureBackend(std::move(b));
    const std::string id = "fake-1";
    if (order == 0) ASSERT_EQ(e.startDevice(), 0);
    ASSERT_EQ(e.insertSetInput(1, &id, 0), 0);
    if (order == 1) ASSERT_EQ(e.startDevice(), 0);
    for (int i = 0; i < 20; ++i) {
      mic->last->feed(kBlock);
      w.pump();
    }
    target[order] = e.inputTargetForTest(1);
  }
  EXPECT_EQ(target[0], kBlock + kBlock + kRate / 500);
  EXPECT_EQ(target[1], target[0]);
}

TEST(OutputDevice, EveryOutputDyingDoesNotReopenAtEachPoll) {
  World w;
  for (auto& [id, end] : w.ends) end.dies[OutputMode::Shared] = 0;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  ASSERT_EQ(e.startDevice(), 0);
  for (int k = 0; k < 200; ++k) {
    w.pump();
    e.pollOutput();
  }
  EXPECT_LE(w.count("open"), 60);
  for (auto& [id, end] : w.ends) end.dies.clear();
  for (int k = 0; k < 80; ++k) {
    w.pump();
    e.pollOutput();
  }
  EXPECT_TRUE(e.deviceHealthy());
}

// I2: what is rendered now is heard after what is queued before it.
TEST(OutputDevice, QueueFramesPerMode) {
  EXPECT_EQ(musian::outputQueueFrames(OutputMode::Shared, 1056, 1056), 1056);
  EXPECT_EQ(musian::outputQueueFrames(OutputMode::LowLatency, 128, 1056), 256);
  EXPECT_EQ(musian::outputQueueFrames(OutputMode::LowLatency, 480, 600), 600);
  EXPECT_EQ(musian::outputQueueFrames(OutputMode::Exclusive, 480, 480), 480);  // one buffer plays, this one is next
}

TEST(OutputDevice, TakeOffsetPerMode) {
  int k = 0;
  for (const auto& [mode, frames, queue] : {std::tuple{OutputMode::Shared, 0, 1056}, std::tuple{OutputMode::LowLatency, 240, 480},
                                            std::tuple{OutputMode::Exclusive, 480, 480}}) {
    World w;
    RecordRig r(w, "offset" + std::to_string(k++));
    ASSERT_EQ(r.e.setOutput(cfg("usb", mode, frames)), 0);
    ASSERT_EQ(r.e.startDevice(), 0);
    r.run(w, 20);
    if (r.mic->last) r.mic->last->feed(kBlock);
    r.e.play();
    w.pump();
    const int fill = static_cast<int>(r.e.inputFillForTest(1));
    r.run(w, 20);
    const std::string t = r.finish(w);
    std::vector<std::string> f;
    for (size_t a = 0, b; a <= t.size(); a = b + 1) {
      b = std::min(t.find('|', a), t.size());
      f.push_back(t.substr(a, b - a));
    }
    ASSERT_GE(f.size(), 5u) << t;
    EXPECT_NEAR(std::stoi(f[3]), queue + fill, 8) << static_cast<int>(mode);
  }
}

// I3
TEST(OutputDevice, InputLatencyComesDownWithTheBuffer) {
  World w;
  RecordRig r(w, "monitor");
  ASSERT_EQ(r.e.setOutput(cfg("usb", OutputMode::Exclusive, 480)), 0);
  ASSERT_EQ(r.e.startDevice(), 0);
  r.run(w, 20);
  const int small = r.e.inputTargetForTest(1);
  ASSERT_EQ(r.e.setOutput(cfg("usb", OutputMode::Exclusive, 4096)), 0);
  r.run(w, 20);
  EXPECT_GE(r.e.inputTargetForTest(1), small + 3000);
  ASSERT_EQ(r.e.setOutput(cfg("usb", OutputMode::Exclusive, 480)), 0);
  r.run(w, 20);
  EXPECT_EQ(r.e.inputTargetForTest(1), small);
}

TEST(OutputDevice, InputWaitingDuringAChangeIsDropped) {
  World w;
  RecordRig r(w, "backlog");
  ASSERT_EQ(r.e.setOutput(cfg("usb", OutputMode::Exclusive, 480)), 0);
  ASSERT_EQ(r.e.startDevice(), 0);
  r.run(w, 20);
  for (int i = 0; i < 2; ++i) r.mic->last->feed(kBlock);  // below the mark that trims by itself
  ASSERT_EQ(r.e.setOutput(cfg("speakers", OutputMode::Exclusive, 480)), 0);
  w.pump();
  EXPECT_EQ(static_cast<int>(r.e.inputFillForTest(1)), r.e.inputTargetForTest(1));
}

// I4: the default moves back between two questions.
TEST(OutputDevice, DefaultThatFlipsBackWithARefusedMode) {
  World w;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("", OutputMode::Exclusive, 256)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  for (auto& [id, end] : w.ends) end.refuse[OutputMode::Exclusive] = OutputError::kInUse;
  int asked = 0;
  w.askDefault = [&] { return asked++ == 0 ? "usb" : "speakers"; };
  e.pollOutput();
  w.pump();
  EXPECT_TRUE(e.deviceHealthy());
}

TEST(OutputDevice, TheOldDeviceRendersUntilItIsClosed) {
  World w;
  w.blockOnClose = true;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  e.play();
  w.pump(4);
  const int64_t at = e.position();
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  EXPECT_EQ(e.position(), at + kBlock);  // its last block; the new one was mute
}

TEST(OutputDevice, APassThatIsEndingRefusesWithoutWaiting) {
  World w;
  RecordRig r(w, "ending");
  ASSERT_EQ(r.e.startDevice(), 0);
  r.run(w, 5);
  r.e.play();
  r.run(w, 20);
  r.e.stop();  // no block rendered since: the pass has not ended
  const auto t0 = std::chrono::steady_clock::now();
  EXPECT_EQ(r.e.setOutput(cfg("usb")), OutputError::kRecording);
  EXPECT_LT(std::chrono::steady_clock::now() - t0, std::chrono::milliseconds(200));
  EXPECT_FALSE(r.finish(w).empty());
  EXPECT_EQ(r.e.setOutput(cfg("usb")), 0);
}

TEST(OutputDevice, SizesOfOurOwnExclusiveStream) {
  World w;
  w.capsSizes = false;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 256)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  OutputCaps c;
  EXPECT_EQ(e.outputCaps("usb", OutputMode::Exclusive, &c), 0);
  EXPECT_EQ(c.minFrames, 256);
  EXPECT_EQ(c.maxFrames, 256);
  EXPECT_EQ(c.defaultFrames, 256);
}

TEST(OutputDevice, ChangingWhileExporting) {
  const fs::path dir = processTempDir() / "output" / "export";
  fs::create_directories(dir);
  auto render = [&](const std::string& name, bool change) {
    World w;
    Engine e(kRate, w.factory());
    EXPECT_EQ(e.startDevice(), 0);
    const int ch = e.addSynthChannel();
    for (int s = 0; s < 16; s += 4) e.setStep(ch, s, true);
    w.pump(2);
    e.setPatternLength(512);
    EXPECT_EQ(e.exportStart(u8(dir / name), 2, 2, 1, 1, false), 0);
    int n = 0;
    const auto t0 = std::chrono::steady_clock::now();
    while (e.exportState() == musian::ExportJob::kRunning && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(60)) {
      if (change) EXPECT_EQ(e.setOutput(cfg(n % 2 ? "speakers" : "usb", static_cast<OutputMode>(n % 3))), 0);
      ++n;
      w.pump();
    }
    EXPECT_EQ(e.exportState(), musian::ExportJob::kDone);
    return musian::loadAudioFile(u8(dir / name), kRate).buffer;
  };
  const auto a = render("a.wav", false), b = render("b.wav", true);
  ASSERT_TRUE(a && b);
  ASSERT_EQ(a->frames, b->frames);
  float peak = 0;
  for (float x : a->data[0]) peak = std::max(peak, std::fabs(x));
  EXPECT_GT(peak, 0.01f);
  for (size_t i = 0; i < static_cast<size_t>(a->frames); ++i) ASSERT_EQ(a->data[0][i], b->data[0][i]) << i;
}

namespace {
// A device with its own thread, to change it while it really renders.
class ThreadedOutput final : public AudioDevice {
 public:
  explicit ThreadedOutput(std::atomic<int>& inside) : inside_(inside) {}
  ~ThreadedOutput() override { ThreadedOutput::close(); }
  bool open(int, Callback) override { return false; }
  int openWith(const OutputConfig& c, int, Callback cb) override {
    id_ = c.id.empty() ? "speakers" : c.id;
    stop_ = false;
    t_ = std::thread([this, cb = std::move(cb)] {
      std::vector<float> o(256 * 2);
      while (!stop_) {
        ++inside_;
        cb(o.data(), 256);
        --inside_;
        std::this_thread::yield();
      }
    });
    return 0;
  }
  void close() override {
    stop_ = true;
    if (t_.joinable()) t_.join();
  }
  int bufferFrames() const override { return 256; }
  std::string deviceId() const override { return id_; }
  std::string defaultId() override { return "speakers"; }

 private:
  std::atomic<int>& inside_;
  std::atomic<bool> stop_{false};
  std::thread t_;
  std::string id_;
};
}  // namespace

TEST(OutputDevice, ManyChangesWhileTheDevicesRender) {
  std::atomic<int> inside{0};
  Engine e(kRate, [&] { return std::make_unique<ThreadedOutput>(inside); });
  ASSERT_EQ(e.startDevice(), 0);
  const int ch = e.addSynthChannel();
  for (int s = 0; s < 16; ++s) e.setStep(ch, s, true);
  e.play();
  int64_t last = 0;
  for (int i = 0; i < 60; ++i) {
    ASSERT_EQ(e.setOutput(cfg(i % 3 ? "usb" : "speakers", static_cast<OutputMode>(i % 2), 128 + i)), 0);
    e.previewNote(ch, 60, 1.f);
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
    e.pollOutput();
    last = std::max(last, e.position());
  }
  EXPECT_GT(last, 0);
  EXPECT_TRUE(e.deviceHealthy());
  e.stopDevice();
  EXPECT_EQ(inside.load(), 0);
}

TEST(OutputFormat, WritesWhatTheDeviceTakes) {
  using musian::OutputFormat;
  using musian::OutputSample;
  const float in[] = {0.5f, -1.f, 2.f, -2.f, NAN, 0.25f};
  auto write = [&](OutputFormat f) {
    std::vector<unsigned char> o(static_cast<size_t>(3 * f.channels * f.bytesPerSample()), 0xee);
    musian::writeOutput(f, in, 3, o.data());
    return o;
  };
  auto as = [](const std::vector<unsigned char>& o, int bytes) {
    std::vector<int32_t> v;
    for (size_t i = 0; i < o.size(); i += static_cast<size_t>(bytes)) {
      uint32_t u = 0;
      for (int b = 0; b < bytes; ++b) u |= static_cast<uint32_t>(o[i + static_cast<size_t>(b)]) << (8 * b + 32 - 8 * bytes);
      v.push_back(static_cast<int32_t>(u) >> (32 - 8 * bytes));
    }
    return v;
  };
  using V = std::vector<int32_t>;
  EXPECT_EQ(as(write({OutputSample::Int16, 2, 16}), 2), (V{16384, -32768, 32767, -32768, 0, 8192}));
  EXPECT_EQ(as(write({OutputSample::Int24, 2, 24}), 3), (V{4194304, -8388608, 8388607, -8388608, 0, 2097152}));
  EXPECT_EQ(as(write({OutputSample::Int32, 2, 32}), 4),
            (V{1 << 30, INT32_MIN, INT32_MAX, INT32_MIN, 0, 1 << 29}));
  EXPECT_EQ(as(write({OutputSample::Int32, 2, 24}), 4),
            (V{1 << 30, INT32_MIN, 8388607 * 256, INT32_MIN, 0, 1 << 29}));
  EXPECT_EQ(as(write({OutputSample::Int16, 4, 16}), 2), (V{16384, -32768, 0, 0, 32767, -32768, 0, 0, 0, 8192, 0, 0}));
  EXPECT_EQ(as(write({OutputSample::Int16, 1, 16}), 2)[0], -8192);
  const auto f = write({OutputSample::Float32, 2, 32});
  EXPECT_EQ(std::memcmp(f.data(), in, sizeof(in)), 0);
}

TEST(OutputDeviceCApi, ArgumentsAndStoppedState) {
  EXPECT_EQ(musian_output_device_count(nullptr), -1);
  EXPECT_EQ(musian_set_output(nullptr, nullptr, 0, 0), MUSIAN_OUTPUT_BAD_ARGS);
  EXPECT_EQ(musian_output_poll(nullptr), -1);
  EXPECT_EQ(musian_output_info(nullptr, nullptr, nullptr, 0, nullptr, 0), -1);
  MusianEngine* e = musian_create(kRate);
  ASSERT_NE(e, nullptr);
  EXPECT_EQ(musian_set_output(e, nullptr, 3, 0), MUSIAN_OUTPUT_BAD_ARGS);
  EXPECT_EQ(musian_set_output(e, nullptr, 0, -5), MUSIAN_OUTPUT_BAD_ARGS);
  EXPECT_EQ(musian_set_output(e, "somewhere", MUSIAN_OUTPUT_LOW_LATENCY, 128), 0);  // kept for the start
  MusianOutputInfo i{};
  char id[8] = "x", name[8] = "x";
  EXPECT_EQ(musian_output_info(e, &i, id, 8, name, 8), 0);
  EXPECT_EQ(i.state, 0);
  EXPECT_EQ(i.sample_rate, kRate);
  EXPECT_STREQ(id, "");
  EXPECT_STREQ(name, "");
  EXPECT_EQ(musian_output_poll(e), 0);
  MusianOutputCaps c{};
  EXPECT_EQ(musian_output_caps(e, nullptr, 7, &c), MUSIAN_OUTPUT_BAD_ARGS);
  EXPECT_EQ(musian_output_caps(e, nullptr, 0, nullptr), MUSIAN_OUTPUT_BAD_ARGS);
  EXPECT_EQ(musian_output_device_info(e, 999, id, 8, name, 8, nullptr, nullptr), -1);
  musian_destroy(e);
}
