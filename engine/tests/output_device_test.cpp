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
#include <iostream>
#include <map>
#include <memory>
#include <random>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

#include "core/background_answer.h"
#include "core/output_choice.h"
#include "engine.h"
#include "io/audio_file.h"
#include "io/wav_writer.h"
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
  int block = kBlock;                       // frames per callback
  bool listFails = false;                   // Windows does not tell what is there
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
  std::optional<musian::OutputsNow> outputsNow() override {
    if (w_.listFails) return std::nullopt;
    musian::OutputsNow n{w_.def, {}};
    for (const auto& [id, e] : w_.ends)
      if (e.present) n.formats[id] = std::to_string(e.format);
    return n;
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
    std::vector<float> o(static_cast<size_t>(w_.block) * 2);
    if (healthy_ && cb_) cb_(o.data(), w_.block);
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

// The views and the CPU number (plan 31) over the output of plan 29.
TEST(OutputDevice, TapsLoudnessAndLoadGoOnOverChangesAndALoss) {
  static int64_t now;
  now = 0;
  const fs::path p = processTempDir() / "tap_sine.wav";
  constexpr double kW = 2 * 3.14159265358979323846 * 1000 / kRate;
  std::vector<float> x(static_cast<size_t>(20 * kRate));
  for (size_t f = 0; f < x.size(); ++f) x[f] = 0.1f * static_cast<float>(std::sin(kW * static_cast<double>(f)));
  musian::WavWriter wav;
  ASSERT_TRUE(wav.open(p, kRate, 2, musian::WavWriter::kFloat32));
  ASSERT_TRUE(wav.write(x.data(), x.data(), static_cast<int>(x.size())));
  ASSERT_TRUE(wav.finish());

  World w;
  Engine e(kRate, w.factory());
  e.setClockForTest([] { return now; });
  const int t = e.addTrack();
  ASSERT_GT(e.loadClip(t, u8(p), 0), 0);
  ASSERT_EQ(e.routeTrack(t, 1), 0);
  e.setSongMode(true);
  ASSERT_EQ(e.scopeWatch(1, -1, true), 0);
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::LowLatency, 128)), 0);
  ASSERT_EQ(e.startDevice(), 0);
  e.play();

  int64_t pos = 0;
  std::vector<float> heard, lr(4096 * 2);
  musian::LoudnessMeter::Values v;
  const auto sound = [&](int block, int seconds) {
    w.block = block;
    for (int64_t f = 0; f < static_cast<int64_t>(seconds) * kRate; f += block) {
      w.pump();
      if (e.position() % (kRate / 4) < block) {
        for (int n; (n = e.scopeRead(1, -1, &pos, lr.data(), 4096)) > 0;) heard.insert(heard.end(), lr.begin(), lr.begin() + n * 2);
        ASSERT_EQ(e.loudness(1, -1, &v), 1);
      }
    }
  };
  sound(128, 2);
  ASSERT_EQ(e.setOutput(cfg("speakers", OutputMode::Exclusive, 256)), 0);
  sound(256, 2);
  // Everything is unplugged: at rest, watched all the same.
  w.unplug("usb");
  w.unplug("speakers");
  e.pollOutput();
  now += 300'000'000;
  EXPECT_EQ(e.loudness(1, -1, &v), 0);
  EXPECT_EQ(e.cpuLoad().average, 0.f);
  w.plug("usb");
  w.def = "usb";
  for (int k = 0; k < 40 && !e.deviceHealthy(); ++k) e.pollOutput();
  ASSERT_TRUE(e.deviceHealthy());
  sound(kBlock, 2);
  EXPECT_NEAR(v.integrated, -20.0, 0.1);
  EXPECT_NEAR(v.truePeak, -20.0, 0.1);  // no edge where the devices changed
  EXPECT_EQ(e.cpuLoad().late, 0);
  // The tap holds one sine without a seam, once it has started.
  size_t from = 0;
  while (from + 2 < heard.size() && std::fabs(heard[from]) < 0.05f) from += 2;
  from += 960;
  ASSERT_GT(heard.size(), from + 5 * kRate * 2);
  double worst = 0;
  for (size_t f = from + 4; f < heard.size(); f += 2)
    worst = std::max(worst, std::fabs(heard[f] - 2 * std::cos(kW) * heard[f - 2] + heard[f - 4]));
  EXPECT_LT(worst, 1e-4);
}

// Plan 30 over plan 29: keys held and a pass of notes while the output changes
// or goes away.
TEST(OutputDevice, HeldKeysAndAPassOfNotesOverChangesAndALoss) {
  World w;
  int64_t frames = 0;
  Engine e(kRate, w.factory());
  e.setLiveClockForTest([&] { return 5'000'000'000 + frames * 1'000'000'000 / kRate; });
  const auto sound = [&](int blocks) {
    float p = 0;
    for (int i = 0; i < blocks; ++i) {
      p = std::max(p, w.pump());
      frames += w.block;
    }
    return p;
  };
  const auto events = [&](int type) {
    std::vector<musian::LiveStamp> all(1000), some;
    all.resize(static_cast<size_t>(e.midiPoll(all.data(), 1000)));
    for (const auto& s : all)
      if (s.type == type) some.push_back(s);
    return some;
  };
  constexpr int kOn = musian::LiveStamp::kNoteOn, kOff = musian::LiveStamp::kNoteOff;
  // A key pressed now is stamped with what is heard of the device that plays.
  const auto stampedAsHeard = [&](int ch, int pitch) {
    ASSERT_EQ(w.live.size(), 1u);
    const int64_t heard = e.position() - w.live[0]->bufferFrames();
    ASSERT_EQ(e.liveNoteOn(ch, pitch, 1.f), 0);
    ASSERT_GT(sound(20), 0.f);
    const auto on = events(kOn);
    ASSERT_EQ(on.size(), 1u);
    EXPECT_NEAR(static_cast<double>(on[0].frame), static_cast<double>(heard), 2.0);
  };

  ASSERT_EQ(e.startDevice(), 0);
  const int ch = e.addInstrumentChannel(musian::Instrument::kTriOsc);
  ASSERT_GT(ch, 0);
  e.setSongMode(true);
  sound(200);
  e.play();
  sound(200);
  stampedAsHeard(ch, 60);
  // Another device: the key goes on and still has its end.
  ASSERT_EQ(e.setOutput(cfg("usb", OutputMode::Exclusive, 256)), 0);
  EXPECT_GT(sound(200), 0.f);
  EXPECT_TRUE(events(kOff).empty());
  e.liveNoteOff(ch, 60);
  sound(300);
  EXPECT_EQ(events(kOff).size(), 1u);
  EXPECT_EQ(sound(20), 0.f);
  stampedAsHeard(ch, 62);
  e.liveNoteOff(ch, 62);
  sound(300);
  e.stop();
  sound(5);
  events(kOff);

  // Lost in a pass of notes, with a key held.
  ASSERT_EQ(e.recordSetNotes(true), 0);
  ASSERT_EQ(e.recordSet(true, false), 0);
  e.play();
  sound(100);
  ASSERT_EQ(e.recordState(), 2);
  ASSERT_EQ(e.liveNoteOn(ch, 64, 1.f), 0);
  ASSERT_GT(sound(20), 0.f);
  w.unplug("usb");
  w.unplug("speakers");
  frames += kRate;
  EXPECT_EQ(e.pollOutput(), 1);
  EXPECT_FALSE(e.deviceHealthy());
  e.liveNoteOff(ch, 64);  // the key is let go while nothing plays
  ASSERT_EQ(e.liveNoteOn(ch, 65, 1.f), 0);  // and one is pressed: stale when sound is back
  const int64_t at = e.position();
  w.plug("speakers");
  w.def = "speakers";
  for (int k = 0; k < 40 && !e.deviceHealthy(); ++k) e.pollOutput();
  ASSERT_TRUE(e.deviceHealthy());
  sound(300);
  const auto off = events(kOff);
  ASSERT_EQ(off.size(), 1u);
  EXPECT_EQ(off[0].data, 64);
  EXPECT_TRUE(off[0].forced);
  EXPECT_EQ(sound(20), 0.f);  // nothing stuck
  EXPECT_EQ(e.recordState(), 2);  // the pass goes on
  EXPECT_GT(e.position(), at);
  stampedAsHeard(ch, 67);
  e.stop();
  sound(300);
  EXPECT_EQ(events(kOff).size(), 1u);
  EXPECT_EQ(sound(20), 0.f);
  for (int k = 0; k < 2000 && e.recordState() == 2; ++k) std::this_thread::sleep_for(std::chrono::milliseconds(2));
  EXPECT_EQ(e.recordState(), 3);
  EXPECT_EQ(e.recordTrouble(), 0);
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

// No output is left, and none may come: Stop still ends the pass, before or
// after the loss was noticed.
TEST(OutputDevice, StopWithNoOutputLeftEndsThePass) {
  for (const auto& [noticed, pause] : {std::pair{true, false}, {false, false}, {true, true}, {false, true}}) {
    SCOPED_TRACE(::testing::Message() << noticed << pause);
    World w;
    RecordRig r(w, "nooutput");
    ASSERT_EQ(r.e.recordSetNotes(true), 0);
    ASSERT_EQ(r.e.startDevice(), 0);
    const int ch = r.e.addInstrumentChannel(musian::Instrument::kTriOsc);
    r.run(w, 5);
    r.e.play();
    r.run(w, 50);
    r.e.liveNoteOn(ch, 60, 1.f);
    r.run(w, 5);
    ASSERT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
    w.unplug("usb");
    w.unplug("speakers");
    if (noticed) r.e.pollOutput();
    const int64_t stood = r.e.position();
    pause ? r.e.pause() : r.e.stop();
    r.e.pollOutput();
    for (int k = 0; k < 2000 && r.e.recordState() == musian::Recorder::kRecordingState; ++k)
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    EXPECT_EQ(r.e.recordState(), musian::Recorder::kFinished);
    EXPECT_FALSE(r.e.recordTakes().empty());
    std::vector<musian::LiveStamp> got(100);
    got.resize(static_cast<size_t>(r.e.midiPoll(got.data(), 100)));
    EXPECT_EQ(std::count_if(got.begin(), got.end(), [](const auto& s) { return s.type == musian::LiveStamp::kNoteOff; }), 1);
    // An output is back: everything as usual.
    w.plug("speakers");
    w.def = "speakers";
    for (int k = 0; k < 40 && !r.e.deviceHealthy(); ++k) r.e.pollOutput();
    ASSERT_TRUE(r.e.deviceHealthy());
    const int64_t at = r.e.position();
    r.run(w, 5);
    EXPECT_EQ(r.e.position(), at);
    EXPECT_EQ(at, pause ? stood : 0);
  }
}

// The output died, or only stopped asking (its driver hangs), and no poll has
// noticed: Stop ends the pass all the same, and Play begins the next at once.
TEST(OutputDevice, StopThenPlayOnADeadOutputBeginsTheNextPass) {
  enum { kDead, kStalled, kAllGone };
  for (const int how : {kDead, kStalled, kAllGone})
    for (const auto& [running, pause] : {std::pair{true, false}, {true, true}, {false, false}}) {
      const bool notes = how != kDead || pause;  // with a take of audio too, or without
      SCOPED_TRACE(::testing::Message() << "how " << how << " running " << running << " pause " << pause);
      World w;
      RecordRig r(w, "deadplay" + std::to_string(how) + std::to_string(running) + std::to_string(pause));
      if (notes) {
        ASSERT_EQ(r.e.recordSetNotes(true), 0);
        ASSERT_EQ(r.e.recordSetAudio(false), 0);
      }
      ASSERT_EQ(r.e.startDevice(), 0);
      r.run(w, 5);
      const auto fail = [&] {
        if (how != kStalled) w.unplug("speakers");
        if (how == kAllGone) w.unplug("usb");
      };
      if (!running) fail();  // the pass is armed, no render has seen it
      r.e.play();
      if (running) {
        r.run(w, 50);
        ASSERT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
        fail();
      }
      const auto t0 = std::chrono::steady_clock::now();
      pause ? r.e.pause() : r.e.stop();
      r.e.play();
      const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count();
      ASSERT_LT(ms, 1500);
      EXPECT_EQ(r.e.pollOutput(), 1);  // the app is told
      if (how == kAllGone) {
        w.plug("speakers");
        w.def = "speakers";
        for (int k = 0; k < 40 && !r.e.deviceHealthy(); ++k) r.e.pollOutput();
      }
      ASSERT_TRUE(r.e.deviceHealthy());
      r.run(w, 50);
      EXPECT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
      r.e.stop();
      for (int k = 0; k < 2000 && r.e.recordState() == musian::Recorder::kRecordingState; ++k) {
        r.run(w, 1);
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
      }
      EXPECT_EQ(r.e.recordState(), musian::Recorder::kFinished);
      const std::string takes = r.e.recordTakes();
      EXPECT_EQ(std::count(takes.begin(), takes.end(), '|'), notes ? 0 : 2 * 4) << takes;  // both passes
    }
}

// An output lost during the count-in: the take is aligned with the one that
// plays when it begins.
TEST(OutputDevice, ATakeHasTheLatencyOfTheOutputItBeginsOn) {
  const auto offset = [](bool lost) {
    World w;
    RecordRig r(w, lost ? "countlost" : "countkept");
    r.e.recordSet(true, true);
    EXPECT_EQ(r.e.setOutput(lost ? cfg("usb", OutputMode::Exclusive, 256) : cfg("speakers")), 0);
    EXPECT_EQ(r.e.startDevice(), 0);
    r.run(w, 20);
    r.e.play();
    r.run(w, 50);
    EXPECT_EQ(r.e.recordState(), musian::Recorder::kCountInState);
    if (lost) {
      w.unplug("usb");
      EXPECT_EQ(r.e.pollOutput(), 1);
    }
    r.run(w, 250);
    EXPECT_EQ(r.e.recordState(), musian::Recorder::kRecordingState);
    std::istringstream line(r.finish(w));
    std::string f;
    for (int i = 0; i < 4; ++i) std::getline(line, f, '|');
    return std::stoi(f);
  };
  EXPECT_NEAR(offset(true), offset(false), 100);  // 800 between the two outputs
}

// After Stop automated values stay until something is played. The output may go
// in that time: the song and a key begin as they did at first.
TEST(OutputDevice, LostInTheHoldAfterStop) {
  for (const bool key : {false, true}) {
    SCOPED_TRACE(key);
    World w;
    Engine e(kRate, w.factory());
    ASSERT_EQ(e.startDevice(), 0);
    const int ch = e.addInstrumentChannel(musian::Instrument::kTriOsc);
    ASSERT_EQ(e.routeChannel(ch, 1), 0);
    const int32_t st = 0, len = 96;
    const uint8_t pitch = 57;
    const float vel = 1.f;
    e.setChannelNotesIn(1, ch, &st, &len, &pitch, &vel, nullptr, 1);
    ASSERT_GT(e.addPatternClip(e.addTrack(), 1, 0, 96000, 0), 0);
    const int a = e.automationCreate({musian::kAutoInsertVolume, 1, 0, 0});
    const float ticks[2] = {0, 96}, values[2] = {0.8f, 0.f};
    ASSERT_EQ(e.automationSetPoints(a, ticks, values, nullptr, nullptr, 2), 0);
    ASSERT_GT(e.addAutomationClip(e.addTrack(), a, 24000, 24000, 0), 0);
    e.setSongMode(true);
    const auto begin = [&] {
      if (key) {
        e.liveNoteOn(ch, 57, 1.f);
      } else {
        e.play();
      }
      const float p = w.pump(8);
      if (key) e.liveNoteOff(ch, 57);
      return p;
    };
    w.pump(20);
    const float first = begin();
    ASSERT_GT(first, 0.05f);
    e.stop();
    w.pump(100);
    e.play();
    w.pump(110);  // past the fade: at 0
    e.stop();
    w.pump(3);
    w.unplug("usb");
    w.unplug("speakers");
    e.pollOutput();
    e.stop();
    w.plug("speakers");
    w.def = "speakers";
    for (int k = 0; k < 40 && !e.deviceHealthy(); ++k) e.pollOutput();
    ASSERT_TRUE(e.deviceHealthy());
    w.pump(100);
    EXPECT_NEAR(begin(), first, 0.02f * first);
  }
}

TEST(OutputDevice, ADeadOutputNeverBlocksTheChoiceBecauseOfAnArmedPass) {
  World w;
  RecordRig r(w, "dead");
  ASSERT_EQ(r.e.startDevice(), 0);
  r.e.play();
  w.unplug("speakers");  // the pass waits for a render that never comes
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
                "stall:usb:2 steady =usb:0 keep:usb:0:300 ok:usb +hdmi keep:usb:0:300 ~usb =usb:2"},
        LossRow{"ExclusiveThatStallsAskedAgain", cfg("usb", OutputMode::Exclusive, 256),
                "stall:usb:2 steady =usb:0 keep:usb:0:50 ok:usb asks: keep:usb:2:5"},
        LossRow{"ChosenThatStalls", cfg("usb"), "stall:usb:0 steady =speakers:0 keep:speakers:0:300 ok:usb +hdmi =usb:0"},
        LossRow{"ChosenInUseThenTheSubstituteGoes", cfg("usb"),
                "refuse:usb:0 =speakers:0 keep:speakers:0:100 -speakers +hdmi def:hdmi =hdmi:0"},
        LossRow{"NothingThenPlugged", cfg("usb"), "refuse:usb:0 =speakers:0 keep:speakers:0:100 -speakers def: =none =none +hdmi def:hdmi =hdmi:0"},
        LossRow{"OnlyOneInUseByAnotherProgram", cfg(""), "-usb refuse:speakers:0 =none =none =none =none =none =none ok:speakers =speakers:0"},
        LossRow{"DefaultThatStalls", cfg(""), "stall:speakers:0 steady =usb:0"},
        LossRow{"EverythingOfTheChosenStalls", cfg("usb", OutputMode::Exclusive, 256),
                "stall:usb:2 stall:usb:0 steady =usb:0 =speakers:0 keep:speakers:0:300"},
        LossRow{"TwoStallTheThirdPlays", cfg("usb"), "+hdmi stall:usb:0 stall:speakers:0 steady =speakers:0 =hdmi:0"},
        LossRow{"NewDefaultRefusesTheMode", cfg("", OutputMode::Exclusive, 256),
                "=speakers:2 refuse:usb:2 def:usb =usb:0 keep:usb:0:100"},
        LossRow{"NewDefaultStalls", cfg(""), "=speakers:0 stall:usb:0 def:usb =usb:0 =speakers:0"},
        LossRow{"AnotherDevicePluggedDoesNotCut", cfg("usb", OutputMode::Exclusive, 256),
                "refuse:usb:2 =usb:0 ok:usb +hdmi keep:usb:0:50 -hdmi keep:usb:0:50"},
        LossRow{"ARefusedBufferLeavesTheDefaultOne", cfg("usb", OutputMode::Shared, 256), "=usb:0 !usb =usb:0 !usb =usb:0 keep:usb:0:50"},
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

TEST(BackgroundAnswer, NeverWaitsAndDropsOldNews) {
  std::atomic<int> n{0};
  std::atomic<bool> hold{true};
  musian::BackgroundAnswer<int> a([&]() -> std::optional<int> {
    while (hold) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    return ++n;
  });
  auto until = [&] {
    std::optional<int> x;
    for (int i = 0; i < 5000 && !(x = a.next()); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    return x;
  };
  EXPECT_FALSE(a.next());
  EXPECT_FALSE(a.next());  // still held: no second question
  hold = false;
  EXPECT_EQ(until(), 1);
  while (n < 2) std::this_thread::sleep_for(std::chrono::milliseconds(1));  // asked anew with the answer
  a.outdate();
  EXPECT_EQ(until(), 3);  // the second was from before
}

// Not being told what is there is no news: what plays goes on.
TEST(OutputDevice, AFailedQueryIsNotEverythingUnplugged) {
  for (const OutputConfig& wish : {cfg(""), cfg("usb", OutputMode::Exclusive, 256)})
    for (const bool fromTheStart : {false, true}) {
      World w;
      w.listFails = fromTheStart;
      Engine e(kRate, w.factory());
      ASSERT_EQ(e.setOutput(wish), 0);
      ASSERT_EQ(e.startDevice(), 0);
      w.log.clear();
      for (int k = 0; k < 6; ++k) {
        w.listFails = k < 3;
        w.pump();
        EXPECT_EQ(e.pollOutput(), 0) << k;
        EXPECT_EQ(e.outputInfo().state, OutputInfo::kRunning) << k;
      }
      EXPECT_TRUE(w.log.empty()) << w.log.front();
      // A stream that dies meanwhile is still replaced.
      w.listFails = true;
      w.unplug(e.outputInfo().id);
      EXPECT_EQ(e.pollOutput(), 1);
      EXPECT_TRUE(e.deviceHealthy());
    }
}

TEST(OutputDevice, TheOnlyOutputIsBackSoonAfterStallingForLong) {
  World w;
  w.unplug("usb");
  w.ends["speakers"].dies[OutputMode::Shared] = 0;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.startDevice(), 0);
  for (int k = 0; k < 100; ++k) {
    w.pump();
    e.pollOutput();
  }
  w.ends["speakers"].dies.clear();
  int silent = 0;
  while (w.pump(), e.pollOutput(), w.pump(), !e.deviceHealthy()) ASSERT_LE(++silent, 2);
}

TEST(OutputDevice, ARefusedChoiceDoesNotForgiveTheStalledOne) {
  World w;
  w.ends["usb"].dies[OutputMode::Shared] = 0;
  Engine e(kRate, w.factory());
  ASSERT_EQ(e.setOutput(cfg("usb")), 0);
  ASSERT_EQ(e.startDevice(), 0);
  for (int k = 0; k < 5; ++k) {
    w.pump();
    e.pollOutput();
  }
  ASSERT_EQ(e.outputInfo().id, "speakers");
  w.ends["speakers"].refuse[OutputMode::Exclusive] = OutputError::kInUse;
  ASSERT_NE(e.setOutput(cfg("speakers", OutputMode::Exclusive)), 0);
  w.log.clear();
  for (int k = 0; k < 20; ++k) {
    w.pump();
    e.pollOutput();
  }
  EXPECT_EQ(w.count("open usb"), 0);
}

// The rules without devices.
TEST(OutputChoice, Order) {
  using musian::nextOutput;
  using musian::OutputKey;
  musian::OutputScene s;
  s.wish = cfg("usb", OutputMode::Exclusive, 256);
  s.now = {"speakers", {{"hdmi", ""}, {"speakers", ""}, {"usb", ""}}};
  const std::vector<OutputKey> order{{"usb", OutputMode::Exclusive, 256}, {"usb"}, {"speakers"}, {"hdmi"}};
  for (const OutputKey& k : order) {
    const auto c = nextOutput(s);
    ASSERT_TRUE(c);
    EXPECT_EQ(c->key, k);
    s.tried.insert(k);
  }
  EXPECT_FALSE(nextOutput(s));
  s.tried.clear();
  // Dead ones after the untouched, then the one left alone the longest.
  int age = 3;
  for (const OutputKey& k : order) s.trouble[k] = {2, true, 0, 60, age++};
  EXPECT_EQ(nextOutput(s)->key, order[3]);
  s.trouble.erase(order[2]);
  EXPECT_EQ(nextOutput(s)->key, order[2]);
  s.trouble[order[2]] = {1, false, 0, 0, 0};
  s.revive = order[2];
  EXPECT_EQ(nextOutput(s)->key, order[2]);
  s.revive.reset();
  for (auto& [k, t] : s.trouble) t = {3, true, 0, 60, 1};
  EXPECT_FALSE(nextOutput(s));  // 2 polls apart when nothing plays
  // Over a substitute.
  s.trouble.clear();
  s.playing = order[1];
  EXPECT_FALSE(nextOutput(s));  // the same device: not without a reason
  s.fresh = {"hdmi"};
  EXPECT_FALSE(nextOutput(s));
  s.fresh = {"usb"};
  EXPECT_EQ(nextOutput(s)->key, order[0]);
  s.fresh.clear();
  s.playing = order[2];
  EXPECT_EQ(nextOutput(s)->key, order[0]);
  s.trouble[order[0]] = {0, false, 3, 4, 3};
  EXPECT_EQ(nextOutput(s)->key, order[1]);
  s.trouble[order[1]] = {1, true, 0, 0, 99};
  EXPECT_FALSE(nextOutput(s));
  s.trouble[order[0]].age = 4;
  EXPECT_EQ(nextOutput(s)->key, order[0]);
}

// Anything may happen to three outputs, between polls a second apart.
TEST(OutputDevice, WhateverHappensSomethingPlaysAndNothingIsCutForNothing) {
  int longest = 0, longestBack = 0;
  for (uint32_t seed = 1; seed <= 200; ++seed) {
    SCOPED_TRACE(seed);
    std::mt19937 rng(seed);
    auto pick = [&](int n) { return static_cast<int>(rng() % static_cast<uint32_t>(n)); };
    World w;
    w.block = 32;  // a "second" is 2 of these
    w.ends["hdmi"] = {"Monitor", true, {}, false, {}, 0};
    const std::string ids[] = {"hdmi", "speakers", "usb"};
    const OutputMode modes[] = {OutputMode::Shared, OutputMode::LowLatency, OutputMode::Exclusive};
    Engine e(kRate, w.factory());
    e.setOutputSteadyFramesForTest(4 * w.block);
    OutputConfig wish = cfg(pick(2) ? ids[pick(3)] : "", modes[pick(3)], pick(2) * 256);
    ASSERT_EQ(e.setOutput(wish), 0);
    e.startDevice();
    std::set<std::string> stalledOnce;  // since the last change
    int silent = 0;
    for (int poll = 0; poll < 150; ++poll) {
      bool changed = false;
      for (int k = pick(3) ? 0 : 1 + pick(2); k > 0; --k) {
        const std::string id = ids[pick(3)];
        auto& end = w.ends[id];
        switch (pick(8)) {
          case 0:
            if (end.present) w.unplug(id);
            else w.plug(id);
            if (w.def.empty() && end.present) w.def = id;
            changed = true;
            break;
          case 1:
            if (FakeOutput* d = w.on(id)) d->die();
            break;
          case 2:
            ++end.format;
            if (FakeOutput* d = w.on(id)) d->die();
            changed = changed || end.present;
            break;
          case 3:
            if (end.present && w.def != id) {
              w.def = id;
              changed = true;
            }
            break;
          case 4: end.refuse[modes[pick(3)]] = OutputError::kInUse; end.hiddenRefusal = pick(2); break;
          case 5: end.dies[modes[pick(3)]] = 0; break;
          case 6: end.dies.clear(); end.refuse.clear(); break;
          case 7: {
            const OutputConfig next = cfg(pick(2) ? id : "", modes[pick(3)], pick(2) * 256);
            if (e.setOutput(next) == 0) {
              wish = next;
              stalledOnce.clear();
            }
            changed = true;  // the user's doing: what it did to the sound is not judged
            break;
          }
        }
      }
      if (changed) {
        stalledOnce.clear();
        silent = 0;  // everything gets its chance again
      }
      const OutputInfo before = e.outputInfo();
      const bool playing = e.deviceHealthy();
      const int closes = w.count("close"), opens = w.count("open");
      e.pollOutput();
      const OutputInfo after = e.outputInfo();
      ASSERT_LE(w.live.size(), 1u);
      if (playing && !changed && w.count("close") != closes) {
        const std::string own = wish.id.empty() ? w.def : wish.id;
        ASSERT_TRUE(after.id == own || (after.id == w.def && before.id != own)) << poll << " " << before.id << " -> " << after.id;
        ASSERT_TRUE(before.id != after.id) << poll;  // the same device reopened
      }
      w.pump(2);
      if (!e.deviceHealthy() && !after.id.empty()) stalledOnce.insert(after.id);
      // Is there one that plays when opened in shared mode?
      int stalling = 0;
      bool good = false, goodBack = false;
      for (const auto& [id, end] : w.ends) {
        if (!end.present) continue;
        const bool chosen = id == (wish.id.empty() ? w.def : wish.id), plain = wish.mode == OutputMode::Shared && !wish.bufferFrames;
        stalling += static_cast<int>(end.dies.count(OutputMode::Shared)) +
                    (chosen && !plain ? static_cast<int>(end.dies.count(wish.mode)) : 0);
        if (end.refuse.count(OutputMode::Shared) || end.dies.count(OutputMode::Shared)) continue;
        (stalledOnce.count(id) ? goodBack : good) = true;
      }
      if (playing && w.count("open") == opens) silent = 0;  // it can only have died after the poll
      else silent = e.deviceHealthy() || (!good && !goodBack) ? 0 : silent + 1;
      if (good) {
        ASSERT_LE(silent, std::max(2, stalling)) << poll;  // each that does not play takes its poll once
        longest = std::max(longest, silent);
      } else {
        longestBack = std::max(longestBack, silent);
      }
    }
  }
  EXPECT_LE(longestBack, 5);  // it stalled before: its turn among the others that did
  RecordProperty("longest", longest);
  std::cout << "longest silence " << longest << ", " << longestBack << " when the good one had stalled before\n";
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
  EXPECT_LE(w.count("open"), 150);  // nothing plays: each rests up to 2 polls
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
  explicit ThreadedOutput(std::atomic<int>& inside, std::atomic<bool>* asleep = nullptr) : inside_(inside), asleep_(asleep) {}
  ~ThreadedOutput() override { ThreadedOutput::close(); }
  bool open(int, Callback) override { return false; }
  int openWith(const OutputConfig& c, int, Callback cb) override {
    id_ = c.id.empty() ? "speakers" : c.id;
    stop_ = false;
    t_ = std::thread([this, cb = std::move(cb)] {
      std::vector<float> o(256 * 2);
      while (!stop_) {
        if (!asleep_ || !*asleep_) {
          ++inside_;
          cb(o.data(), 256);
          --inside_;
        }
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
  std::atomic<bool>* asleep_;  // it stops asking, and is healthy
  std::atomic<bool> stop_{false};
  std::thread t_;
  std::string id_;
};
}  // namespace

// A stalled output comes back to life around the moment it is given up.
TEST(OutputDevice, AStalledOutputThatWakesUpDuringStopAndPlay) {
  std::atomic<int> inside{0};
  std::atomic<bool> asleep{false};
  Engine e(kRate, [&] { return std::make_unique<ThreadedOutput>(inside, &asleep); });
  ASSERT_EQ(e.recordSetNotes(true), 0);
  ASSERT_EQ(e.recordSet(true, false), 0);
  ASSERT_EQ(e.startDevice(), 0);
  const auto recording = [&] {
    const auto t0 = std::chrono::steady_clock::now();
    while (e.recordState() != musian::Recorder::kRecordingState && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(5))
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    return e.recordState() == musian::Recorder::kRecordingState;
  };
  e.play();
  ASSERT_TRUE(recording());
  for (const int wakes : {0, 5, 100, 480, 495, 500, 505, 520, 700}) {
    SCOPED_TRACE(wakes);
    asleep = true;
    std::thread waker([&] {
      std::this_thread::sleep_for(std::chrono::milliseconds(wakes));
      asleep = false;
    });
    const auto t0 = std::chrono::steady_clock::now();
    wakes % 2 ? e.pause() : e.stop();
    e.play();
    EXPECT_LT(std::chrono::steady_clock::now() - t0, std::chrono::milliseconds(1900));
    waker.join();
    EXPECT_TRUE(recording());
  }
  e.stopDevice();
  EXPECT_EQ(inside.load(), 0);
}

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
