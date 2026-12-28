#include <gtest/gtest.h>

#include <chrono>
#include <climits>
#include <cstdint>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <thread>
#include <vector>

#include "core/input_bus.h"
#include "engine.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "platform/fake_capture.h"
#include "record/recorder.h"
#include "test_dir.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::Engine;
using musian::FakeCaptureBackend;

namespace {
constexpr int kRate = 48000;
constexpr int kBlock = 480;

fs::path tmpDir(const std::string& name) {
  fs::path d = processTempDir() / "record" / name;
  fs::remove_all(d);
  fs::create_directories(d);
  return d;
}
std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
fs::path fromU8(const std::string& s) { return fs::path(std::u8string(s.begin(), s.end())); }

struct Take {
  int insert = 0;
  std::string path;
  int64_t start = 0, offset = 0;
  int channels = 0;
};
std::vector<Take> takes(Engine& e) {
  std::vector<Take> out;
  std::stringstream ss(e.recordTakes());
  std::string l;
  while (std::getline(ss, l)) {
    Take t;
    std::stringstream ls(l);
    std::string f;
    std::getline(ls, f, '|');
    t.insert = std::stoi(f);
    std::getline(ls, t.path, '|');
    std::getline(ls, f, '|');
    t.start = std::stoll(f);
    std::getline(ls, f, '|');
    t.offset = std::stoll(f);
    std::getline(ls, f, '|');
    t.channels = std::stoi(f);
    out.push_back(t);
  }
  return out;
}

// Rig: engine at 48 kHz with a fake source; each step feeds 10 ms of source
// frames then renders 10 ms.
struct Rig {
  Rig(int srcRate, int srcCh, int latency = 0, double f0 = 1000.0, double f1 = 1500.0) : e(kRate, nullptr) {
    auto b = std::make_unique<FakeCaptureBackend>(srcRate, srcCh, latency, f0, f1);
    fake = b.get();
    e.setCaptureBackend(std::move(b));
    rate = srcRate;
    out.resize(kBlock * 2);
  }
  void prefeed(int frames) { fake->last->feed(frames); }
  // Returns the master peak over the steps.
  float run(int steps) {
    float pk = 0;
    for (int i = 0; i < steps; ++i) {
      if (fake->last) fake->last->feed(rate / 100);
      e.renderOffline(out.data(), kBlock);
      for (float x : out) pk = std::max(pk, std::fabs(x));
    }
    return pk;
  }
  int waitState(int notState, int timeoutMs = 20000) {
    const auto t0 = std::chrono::steady_clock::now();
    while (e.recordState() == notState) {
      if (std::chrono::steady_clock::now() - t0 > std::chrono::milliseconds(timeoutMs)) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return e.recordState();
  }
  Engine e;
  FakeCaptureBackend* fake = nullptr;
  int rate = 48000;
  std::vector<float> out;
};

double freqOf(const std::vector<float>& s, int ch, int channels, size_t a, size_t b, int rate) {
  int crossings = 0;
  size_t first = 0, last = 0;
  for (size_t i = a + 1; i < b; ++i) {
    const float p = s[(i - 1) * channels + ch], q = s[i * channels + ch];
    if (p < 0 && q >= 0) {
      if (crossings == 0) first = i;
      last = i;
      ++crossings;
    }
  }
  if (crossings < 2) return 0;
  return (crossings - 1) * static_cast<double>(rate) / static_cast<double>(last - first);
}

// Records `steps` steps on insert 1 with the given mode; returns the takes.
std::vector<Take> recordSimple(Rig& r, const fs::path& dir, int mode, int steps) {
  EXPECT_EQ(r.e.setRecordFolder(u8(dir)), 0);
  const std::string id = "fake-1";
  EXPECT_EQ(r.e.insertSetInput(1, &id, mode), 0);
  r.prefeed(r.rate / 50);
  EXPECT_EQ(r.e.insertArm(1, true), 0);
  EXPECT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(steps);
  EXPECT_EQ(r.e.recordState(), 2);
  r.e.stop();
  r.run(2);
  EXPECT_EQ(r.waitState(2), 3);
  return takes(r.e);
}
}  // namespace

TEST(Recording, ResamplesSourceToEngineRate) {
  const fs::path d = tmpDir("resample");
  Rig r(44100, 1, 0, 1000.0);
  const auto t = recordSimple(r, d, 0, 200);  // 2 s
  ASSERT_EQ(t.size(), 1u);
  const auto w = wavtest::read(fromU8(t[0].path));
  ASSERT_TRUE(w.ok);
  EXPECT_EQ(w.sampleRate, 48000u);
  EXPECT_EQ(w.channels, 1);
  EXPECT_EQ(w.format, 3);
  EXPECT_NEAR(static_cast<double>(w.frames()), 2.0 * kRate, 0.05 * kRate);
  const double f = freqOf(w.floats, 0, 1, 4800, w.frames() - 4800, kRate);
  EXPECT_NEAR(f, 1000.0, 5.0);
}

TEST(Recording, FilePreviewNeverInTheTake) {
  const fs::path d = tmpDir("preview");
  Rig r(48000, 1, 0, 1000.0);
  {
    musian::WavWriter w;
    ASSERT_TRUE(w.open(d / "dc.wav", kRate, 2, musian::WavWriter::kFloat32));
    const std::vector<float> dc(kRate * 5, 0.4f);
    ASSERT_TRUE(w.write(dc.data(), dc.data(), kRate * 5));
    ASSERT_TRUE(w.finish());
  }
  ASSERT_EQ(r.e.previewFile(u8(d / "dc.wav"), 1.f), 0);
  for (int i = 0; i < 5000 && r.e.previewFilePos() <= 0; ++i) {
    r.run(1);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  ASSERT_GT(r.e.previewFilePos(), 0.0);
  const auto t = recordSimple(r, d, 0, 50);
  ASSERT_GT(r.e.previewFilePos(), 0.0);  // it played all along
  ASSERT_EQ(t.size(), 1u);
  const auto w = wavtest::read(fromU8(t[0].path));
  ASSERT_TRUE(w.ok);
  double sum = 0;
  for (float x : w.floats) sum += x;
  EXPECT_NEAR(sum / static_cast<double>(w.floats.size()), 0.0, 0.02);
}
TEST(Recording, ModesPickChannels) {
  for (int mode = 0; mode < 3; ++mode) {
    const fs::path d = tmpDir("mode" + std::to_string(mode));
    Rig r(48000, 2, 0, 500.0, 1500.0);
    const auto t = recordSimple(r, d, mode, 50);
    ASSERT_EQ(t.size(), 1u);
    const auto w = wavtest::read(fromU8(t[0].path));
    ASSERT_TRUE(w.ok);
    const int ch = mode == 2 ? 2 : 1;
    EXPECT_EQ(w.channels, ch);
    EXPECT_EQ(t[0].channels, ch);
    const size_t n = w.frames();
    if (mode == 0) EXPECT_NEAR(freqOf(w.floats, 0, 1, 0, n, kRate), 500.0, 5.0);
    if (mode == 1) EXPECT_NEAR(freqOf(w.floats, 0, 1, 0, n, kRate), 1500.0, 10.0);
    if (mode == 2) {
      EXPECT_NEAR(freqOf(w.floats, 0, 2, 0, n, kRate), 500.0, 5.0);
      EXPECT_NEAR(freqOf(w.floats, 1, 2, 0, n, kRate), 1500.0, 10.0);
    }
  }
  Rig mono(48000, 1);
  const std::string id = "fake-1";
  EXPECT_EQ(mono.e.insertSetInput(1, &id, 1), -1);  // no channel 2 on a mono device
  EXPECT_EQ(mono.e.insertSetInput(1, &id, 3), -1);
}

TEST(Recording, MonitoringOnlyWhenArmedAndMonitorOnThroughInsert) {
  Rig r(48000, 1);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  r.prefeed(960);
  EXPECT_LT(r.run(20), 1e-6f);  // not armed
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  EXPECT_GT(r.run(20), 0.2f);  // monitor defaults on
  ASSERT_EQ(r.e.setInsertMute(1, true), 0);
  r.run(5);  // mute ramp
  EXPECT_LT(r.run(20), 1e-6f);  // heard through the insert (its mute applies)
  ASSERT_EQ(r.e.setInsertMute(1, false), 0);
  ASSERT_EQ(r.e.insertMonitor(1, false), 0);
  r.run(5);
  EXPECT_LT(r.run(20), 1e-6f);
  ASSERT_EQ(r.e.insertMonitor(1, true), 0);
  ASSERT_EQ(r.e.insertSetInput(1, nullptr, 0), 0);  // none
  ASSERT_EQ(r.fake->last, nullptr);  // the engine destroyed the source: nothing left to feed
  r.run(5);
  EXPECT_LT(r.run(20), 1e-6f);
}

TEST(Recording, MasterAndBadArgsRefused) {
  Rig r(48000, 2);
  const std::string id = "fake-1", missing = "nope";
  EXPECT_EQ(r.e.insertSetInput(0, &id, 0), -1);
  EXPECT_EQ(r.e.insertSetInput(65, &id, 0), -1);
  EXPECT_EQ(r.e.insertSetInput(1, &missing, 0), -2);
  r.fake->deny = true;
  EXPECT_EQ(r.e.insertSetInput(1, &id, 0), -3);
  EXPECT_EQ(r.e.insertArm(0, true), -1);
  EXPECT_EQ(r.e.insertMonitor(0, true), -1);
  EXPECT_EQ(r.e.setLatencyCompMs(201), -1);
  EXPECT_EQ(r.e.setLatencyCompMs(-200), 0);
  ASSERT_EQ(r.e.inputDevices().size(), 1u);
  EXPECT_TRUE(r.e.inputDevices()[0].isDefault);

  MusianEngine* c = musian_create(kRate);
  EXPECT_EQ(musian_insert_set_input(c, 0, "x", 0), -1);
  EXPECT_EQ(musian_insert_set_input(c, 1, nullptr, 0), 0);
  EXPECT_EQ(musian_record_state(c), 0);
  EXPECT_EQ(musian_record_dropped(c), 0);
  char buf[4];
  EXPECT_EQ(musian_record_takes(c, buf, 4), 0);
  EXPECT_GE(musian_input_device_count(c), 0);
  musian_destroy(c);
}

TEST(Recording, TwoArmedInsertsTwoFilesSameStart) {
  const fs::path d = tmpDir("two");
  Rig r(48000, 2);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertSetInput(2, &id, 2), 0);
  r.e.setInsertName(1, "Voz");
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  ASSERT_EQ(r.e.insertArm(2, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.seek(12345), 0);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(30);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 2u);
  EXPECT_EQ(t[0].insert, 1);
  EXPECT_EQ(t[1].insert, 2);
  EXPECT_EQ(t[0].start, 12345);
  EXPECT_EQ(t[1].start, 12345);
  EXPECT_EQ(fromU8(t[0].path).filename(), fs::path("Voz_1.wav"));
  EXPECT_EQ(fromU8(t[1].path).filename(), fs::path("Insert 2_1.wav"));
  EXPECT_EQ(t[0].channels, 1);
  EXPECT_EQ(t[1].channels, 2);
  EXPECT_TRUE(fs::exists(fromU8(t[1].path)));
}

TEST(Recording, CountInThenStartsAtOriginalPosition) {
  const fs::path d = tmpDir("countin");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  ASSERT_EQ(r.e.insertMonitor(1, false), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.seek(96000), 0);
  ASSERT_EQ(r.e.recordSet(true, true), 0);
  r.e.play();
  const float click = r.run(10);
  EXPECT_EQ(r.e.recordState(), 1);
  EXPECT_GT(click, 0.05f);  // count-in click even with the metronome off
  EXPECT_EQ(r.e.position(), 96000);
  r.run(200);  // 1 bar at 120 BPM = 2 s
  EXPECT_EQ(r.e.recordState(), 2);
  r.run(20);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 1u);
  EXPECT_EQ(t[0].start, 96000);
}

// The song starts inside the block that ends the count-in: global LFOs run from
// its first frame, whatever the block size, as they do without a count-in.
TEST(Recording, GlobalLfoStartsWithTheCountInsEnd) {
  const fs::path d = tmpDir("countin_lfo");
  std::vector<float> tone(48000 * 2);
  for (size_t i = 0; i < tone.size(); ++i) tone[i] = 0.4f * static_cast<float>(std::sin(static_cast<double>(i / 2) * 0.05));
  const std::string wav = u8(d / "tone.wav");
  musian::WavWriter w;
  ASSERT_TRUE(w.open(fromU8(wav), kRate, 2, musian::WavWriter::kFloat32));
  std::vector<float> side(tone.size() / 2);
  for (size_t i = 0; i < side.size(); ++i) side[i] = tone[2 * i];
  ASSERT_TRUE(w.write(side.data(), side.data(), static_cast<int>(side.size())));
  ASSERT_TRUE(w.finish());
  constexpr int kBar = 96000;  // the count-in at 120 BPM
  for (const int type : {0, 3}) {  // sampler, Tri Osc
    std::vector<float> plain;
    for (const int block : {0, 64, 480, 1000, 4000}) {  // 0: no count-in
      SCOPED_TRACE(block);
      Rig r(48000, 1);
      ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
      const int ch = type == 0 ? r.e.addChannel(wav) : r.e.addInstrumentChannel(type);
      ASSERT_GT(ch, 0);
      ASSERT_EQ(r.e.setInsParam(ch, 1, 20, 0.9f), 0);  // volume LFO, global
      ASSERT_EQ(r.e.setInsParam(ch, 1, 26, 1.f), 0);
      ASSERT_EQ(r.e.setStep(ch, 0, true), 0);
      ASSERT_EQ(r.e.setStep(ch, 3, true), 0);
      const std::string id = "fake-1";
      ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
      ASSERT_EQ(r.e.insertArm(1, true), 0);
      ASSERT_EQ(r.e.insertMonitor(1, false), 0);
      if (block > 0) ASSERT_EQ(r.e.recordSet(true, true), 0);
      r.e.play();
      const int n = block > 0 ? block : 480, lead = block > 0 ? kBar : 0;
      std::vector<float> out(static_cast<size_t>(lead + 48000) * 2);
      for (int f = 0; f < lead + 48000; f += n)
        r.e.renderOffline(out.data() + 2 * static_cast<size_t>(f), std::min(n, lead + 48000 - f));
      out.erase(out.begin(), out.begin() + 2 * lead);
      if (block == 0) {
        plain = out;
        float peak = 0.f;
        for (float x : plain) peak = std::max(peak, std::fabs(x));
        ASSERT_GT(peak, 0.05f);
        continue;
      }
      for (size_t i = 0; i < out.size(); ++i) ASSERT_EQ(out[i], plain[i]) << "frame " << i / 2;
      r.e.stop();
      r.run(2);
    }
  }
}

// The first block after a count-in plays automation like any other: evaluated
// on the song's grid, and a clip that ends inside it lands.
TEST(Recording, AutomationRunsFromTheCountInsEnd) {
  const fs::path d = tmpDir("countin_auto");
  for (const bool map : {false, true}) {
    std::vector<float> plain;
    for (const int block : {0, 64, 480, 1000, 4000}) {  // 0: no count-in
      SCOPED_TRACE(block);
      Rig r(48000, 1);
      ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
      const int ch = r.e.addInstrumentChannel(3);
      ASSERT_GT(ch, 0);
      ASSERT_EQ(r.e.setStep(ch, 0, true), 0);
      ASSERT_EQ(r.e.routeChannel(ch, 1), 0);
      const int track = r.e.addTrack();
      ASSERT_GT(r.e.addPatternClip(track, 1, 0, 96000, 0), 0);
      if (map) {
        const musian::TempoMap::Point pt{0, 120.0, musian::TempoMap::kStep};
        ASSERT_EQ(r.e.setTempoMap(&pt, 1), 0);
      }
      const musian::AutoTarget vol{musian::kAutoChannelVolume, ch, 0, 0};
      for (const musian::AutoTarget t : {vol, musian::AutoTarget{musian::kAutoInsertPan, 1, 0, 0}}) {
        const int id = r.e.automationCreate(t);
        const float ticks[2] = {0, 2}, v[2] = {0.8f, 0.3f};  // 500 frames
        ASSERT_EQ(r.e.automationSetPoints(id, ticks, v, nullptr, nullptr, 2), 0);
        ASSERT_GT(r.e.addAutomationClip(track, id, 0, 500, 0), 0);
      }
      ASSERT_EQ(r.e.setSongMode(true), 0);
      const std::string id = "fake-1";
      ASSERT_EQ(r.e.insertSetInput(2, &id, 0), 0);
      ASSERT_EQ(r.e.insertArm(2, true), 0);
      ASSERT_EQ(r.e.insertMonitor(2, false), 0);
      if (block > 0) ASSERT_EQ(r.e.recordSet(true, true), 0);
      r.e.play();
      const int n = block > 0 ? block : 480, lead = block > 0 ? 96000 : 0, total = lead + 8000;
      std::vector<float> out(static_cast<size_t>(total) * 2);
      for (int f = 0; f < total; f += n)
        r.e.renderOffline(out.data() + 2 * static_cast<size_t>(f), std::min(n, total - f));
      EXPECT_NEAR(r.e.automationValue(vol), 0.3f, 1e-6f);
      out.erase(out.begin(), out.begin() + 2 * lead);
      if (block == 0) plain = out;
      for (size_t i = 0; i < out.size(); ++i) ASSERT_EQ(out[i], plain[i]) << "frame " << i / 2;
      r.e.stop();
      r.run(2);
    }
  }
}

TEST(Recording, StopDuringCountInLeavesNoFile) {
  const fs::path d = tmpDir("countstop");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, true), 0);
  r.e.play();
  r.run(50);
  EXPECT_EQ(r.e.recordState(), 1);
  r.e.stop();
  r.run(5);
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  EXPECT_EQ(r.e.recordState(), 0);
  EXPECT_TRUE(r.e.recordTakes().empty());
  EXPECT_TRUE(fs::is_empty(d));
}

TEST(Recording, TakeOffsetIncludesLatencyAndCompensation) {
  const fs::path d = tmpDir("latency");
  Rig r(48000, 1, 480);  // 10 ms input latency
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  ASSERT_EQ(r.e.setLatencyCompMs(10), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(1000);
  r.run(10);  // stream primed, fill under control
  const int target = r.e.inputTargetForTest(1);
  ASSERT_EQ(target, 480 + 480 + 96);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(20);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 1u);
  // input latency 480 + comp 480 + ring trimmed to its target (no device: 0 output latency)
  EXPECT_NEAR(static_cast<double>(t[0].offset), 480 + 480 + target, 48);  // fill steered to the target (+-1 ms)
  EXPECT_EQ(t[0].start, 0);
}

TEST(Recording, RingOverflowIsCountedNoCrash) {
  const fs::path d = tmpDir("overflow");
  Rig r(48000, 1);
  r.e.pauseRecordWriterForTest(true);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(3000);  // 30 s > the record ring
  EXPECT_GT(r.e.recordDropped(), 0);
  r.fake->last->feed(48000);  // capture ring overflow while recording counts too
  const int64_t before = r.e.recordDropped();
  for (int i = 0; i < 20; ++i) r.fake->last->feed(48000);
  EXPECT_GT(r.e.recordDropped(), before);
  r.e.pauseRecordWriterForTest(false);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 1u);
  const auto w = wavtest::read(fromU8(t[0].path));
  ASSERT_TRUE(w.ok);
  EXPECT_GT(w.frames(), 0u);
  EXPECT_LT(w.frames(), 30u * kRate);
}

TEST(Recording, UnpluggedSourceFinishesTakeWithPartialFile) {
  const fs::path d = tmpDir("unplug");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(100);
  r.fake->last->unplug();
  r.run(10);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 1u);
  const auto w = wavtest::read(fromU8(t[0].path));
  ASSERT_TRUE(w.ok);
  EXPECT_NEAR(static_cast<double>(w.frames()), 1.0 * kRate, 0.05 * kRate);
}

// Drives the Recorder directly (the test thread plays the audio thread) so a
// 30-minute take streams in seconds instead of rendering the whole mixer.
TEST(Recording, ThirtyMinuteTakeHasBoundedMemory) {
  const fs::path d = tmpDir("long");
  std::atomic<int> state{0};
  std::atomic<int64_t> dropped{0};
  std::vector<musian::Recorder::Take> plan(1);
  plan[0].insert = 1;
  plan[0].path = d / "long.wav";
  plan[0].channels = 1;
  constexpr int kN = 4096;
  const int64_t total = int64_t{30} * 60 * kRate;
  {
    musian::Recorder r(kRate, Engine::kMaxBlock, plan, state, dropped, false);
    const size_t fill = 0;
    r.begin(0, &fill);
    std::vector<float> blk(kN);
    for (int i = 0; i < kN; ++i) blk[static_cast<size_t>(i)] = 0.25f * std::sin(0.05f * static_cast<float>(i));
    const float* L[1] = {blk.data()};
    for (int64_t done = 0; done < total; done += kN) {
      while (r.ringFill() > musian::Recorder::kRingFloats / 2) std::this_thread::sleep_for(std::chrono::milliseconds(1));
      r.push(static_cast<int>(std::min<int64_t>(kN, total - done)), L, L);
    }
    r.end();
    const auto t0 = std::chrono::steady_clock::now();
    while (!r.done() && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(120))
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    ASSERT_TRUE(r.done());
    EXPECT_LT(r.peakBufferBytes(), size_t{8} << 20);  // ring + one block, not the take
  }
  EXPECT_EQ(state.load(), 3);
  EXPECT_EQ(dropped.load(), 0);
  EXPECT_EQ(fs::file_size(d / "long.wav"), 44u + 4u * static_cast<uint64_t>(total));
  fs::remove(d / "long.wav");
}

// The folder of the user is gone: the take goes to the default one and that is
// known while it is recorded.
TEST(Recording, AMissingFolderNeverLosesTheTake) {
  const fs::path d = tmpDir("nofolder"), spare = d / "Musian" / "spare";
  std::ofstream(d / "file") << "x";
  for (const fs::path& chosen : {d / "gone" / "Takes", d / "file"}) {
    Rig r(48000, 1);
    r.e.setSpareRecordFolderForTest(spare);
    const auto t = recordSimple(r, chosen, 0, 100);
    EXPECT_EQ(r.e.recordTrouble(), musian::Recorder::kOtherFolder);
    ASSERT_EQ(t.size(), 1u);
    EXPECT_EQ(fromU8(t[0].path).parent_path(), spare);
    EXPECT_NEAR(static_cast<double>(wavtest::read(fromU8(t[0].path)).frames()), 1.0 * kRate, 0.05 * kRate);
  }
  EXPECT_FALSE(fs::exists(d / "gone"));
  Rig ok(48000, 1);  // and a good one is used again; the last folder is made
  const auto t = recordSimple(ok, d / "new", 0, 20);
  EXPECT_EQ(ok.e.recordTrouble(), 0);
  ASSERT_EQ(t.size(), 1u);
  EXPECT_EQ(fromU8(t[0].path).parent_path(), d / "new");
}

TEST(Recording, AFolderGoneDuringTheCountIn) {
  const fs::path d = tmpDir("gonecount"), spare = tmpDir("gonecount_spare");
  fs::create_directories(d / "usb" / "Takes");
  Rig r(48000, 1);
  r.e.setSpareRecordFolderForTest(spare);
  ASSERT_EQ(r.e.setRecordFolder(u8(d / "usb" / "Takes")), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, true), 0);
  r.e.play();
  r.run(50);
  ASSERT_EQ(r.e.recordState(), 1);
  EXPECT_EQ(r.e.recordTrouble(), 0);
  fs::remove_all(d / "usb");
  r.run(200);
  ASSERT_EQ(r.e.recordState(), 2);
  r.e.stop();
  r.run(2);
  EXPECT_EQ(r.waitState(2), 3);
  EXPECT_EQ(r.e.recordTrouble(), musian::Recorder::kOtherFolder);
  ASSERT_EQ(takes(r.e).size(), 1u);
}

// Notes and automation have no file: no folder is made, or missed.
TEST(Recording, APassWithoutAudioNeedsNoFolder) {
  const fs::path d = tmpDir("notesonly");
  std::ofstream(d / "file") << "x";
  for (const auto& [chosen, spare] : {std::pair{u8(d / "gone" / "Takes"), d / "file" / "Own"}, {std::string(), d / "Own"}}) {
    Rig r(48000, 1);
    r.e.setSpareRecordFolderForTest(spare);
    ASSERT_EQ(r.e.setRecordFolder(chosen), 0);
    ASSERT_EQ(r.e.recordSetNotes(true), 0);
    ASSERT_EQ(r.e.recordSet(true, false), 0);
    r.e.play();
    r.run(20);
    ASSERT_EQ(r.e.recordState(), 2);
    r.e.stop();
    r.run(2);
    EXPECT_EQ(r.waitState(2), 3);
    EXPECT_EQ(r.e.recordTrouble(), 0);
    EXPECT_TRUE(takes(r.e).empty());
  }
  EXPECT_EQ(std::distance(fs::directory_iterator(d), {}), 1);
}

// No room is a reason too, unless there is none anywhere.
TEST(Recording, LittleRoomGoesToTheOtherFolder) {
  constexpr uint64_t none = ~uint64_t{0};
  const fs::path d = tmpDir("room"), spare = tmpDir("room_spare");
  for (const auto& [room, spareRoom] : {std::pair{uint64_t{1}, none}, {none, uint64_t{1}}, {none, none}}) {
    std::atomic<int> state{0}, trouble{0};
    std::atomic<int64_t> dropped{0};
    std::vector<musian::Recorder::Take> plan(1);
    plan[0].insert = 1;
    plan[0].name = "Voz";
    musian::Recorder r(kRate, Engine::kMaxBlock, plan, state, dropped, false, {d, spare, room, spareRoom}, &trouble);
    const size_t fill = 0;
    r.begin(0, &fill);
    std::vector<float> blk(480, 0.5f);
    const float* L[1] = {blk.data()};
    r.push(480, L, L);
    r.end();
    while (!r.done()) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    EXPECT_EQ(state.load(), 3);
    const bool other = room == none && spareRoom != none;  // both full: the one that was chosen
    EXPECT_EQ(r.takes()[0].path.parent_path(), other ? spare : d);
    EXPECT_EQ(trouble.load(), other ? musian::Recorder::kOtherFolder : 0);
  }
}

// The file fails while recording (disk full, drive pulled): known at once, and
// what was written stays.
TEST(Recording, AFileThatFailsIsToldAtOnceAndKept) {
  const fs::path d = tmpDir("midfail");
  std::atomic<int> state{0}, trouble{0};
  std::atomic<int64_t> dropped{0};
  std::vector<musian::Recorder::Take> plan(2);
  plan[0].name = "Voz";
  plan[1].name = "Voz";
  plan[1].channels = 2;  // twice the bytes: fails first
  musian::Recorder r(kRate, Engine::kMaxBlock, plan, state, dropped, false, {d, {}, 1, 1, 480 * 4 * 5}, &trouble);
  const size_t fill[2] = {0, 0};
  r.begin(0, fill);
  std::vector<float> blk(480, 0.5f);
  const float* L[2] = {blk.data(), blk.data()};
  for (int k = 0; k < 4; ++k) r.push(480, L, L);
  for (int k = 0; k < 2000 && !trouble.load(); ++k) std::this_thread::sleep_for(std::chrono::milliseconds(1));
  EXPECT_EQ(trouble.load(), musian::Recorder::kFileFailed);
  EXPECT_EQ(state.load(), 2);
  r.end();
  while (!r.done()) std::this_thread::sleep_for(std::chrono::milliseconds(1));
  EXPECT_EQ(state.load(), 4);
  ASSERT_TRUE(r.takes()[0].ok);
  ASSERT_TRUE(r.takes()[1].ok);
  EXPECT_EQ(wavtest::read(r.takes()[0].path).frames(), 4u * 480);  // not cut by the other
  EXPECT_EQ(wavtest::read(r.takes()[1].path).frames(), 2u * 480);
}

TEST(Recording, TheFolderIsCheckedWithoutLeavingAnything) {
  const fs::path d = tmpDir("check");
  std::ofstream(d / "file") << "x";
  Rig r(48000, 1);
  r.e.setSpareRecordFolderForTest(d / "a" / "b" / "c");
  const auto check = [&](const std::string& f) {
    r.e.setRecordFolder(f);
    return r.e.recordCheckFolder();
  };
  EXPECT_EQ(check(u8(d)), 0);
  EXPECT_EQ(check(u8(d / "new")), 0);  // made when it records
  EXPECT_EQ(check(""), 0);
  EXPECT_EQ(check(u8(d / "gone" / "Takes")), 1);
  EXPECT_EQ(check(u8(d / "file")), 1);
  EXPECT_EQ(musian::recordFolderTrouble(d, ~uint64_t{0}), 2);
  EXPECT_EQ(std::distance(fs::directory_iterator(d), {}), 1);
}

TEST(Recording, FileNamesIncrementNeverOverwrite) {
  const fs::path d = tmpDir("names");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  r.e.setInsertName(1, "Voz");
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  std::vector<std::string> names;
  for (int k = 0; k < 3; ++k) {
    if (k == 2) {
      std::FILE* f = nullptr;
      ASSERT_EQ(_wfopen_s(&f, (d / "Voz_3.wav").c_str(), L"wb"), 0);
      std::fputs("keep", f);
      std::fclose(f);
    }
    r.e.play();
    r.run(10);
    r.e.stop();
    r.run(2);
    ASSERT_EQ(r.waitState(2), 3);
    const auto t = takes(r.e);
    ASSERT_EQ(t.size(), 1u);
    names.push_back(u8(fromU8(t[0].path).filename()));
    r.e.recordTakes(SIZE_MAX);  // collected
  }
  EXPECT_EQ(names[0], "Voz_1.wav");
  EXPECT_EQ(names[1], "Voz_2.wav");
  EXPECT_EQ(names[2], "Voz_4.wav");
  EXPECT_EQ(fs::file_size(d / "Voz_3.wav"), 4u);
}

TEST(Recording, ExportExcludesLiveInput) {
  const fs::path d = tmpDir("export");
  Rig r(48000, 1);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(48000);
  EXPECT_GT(r.run(5), 0.2f);
  r.prefeed(48000);
  ASSERT_EQ(r.e.exportStart(u8(d / "x.wav"), 2, 2, 1, 1, false), 0);
  const auto t0 = std::chrono::steady_clock::now();
  while (r.e.exportState() == musian::ExportJob::kRunning && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(30))
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  ASSERT_EQ(r.e.exportState(), musian::ExportJob::kDone);
  const auto w = wavtest::read(d / "x.wav");
  ASSERT_TRUE(w.ok);
  float pk = 0;
  for (float x : w.floats) pk = std::max(pk, std::fabs(x));
  EXPECT_EQ(pk, 0.f);
}

namespace {
// Drives an InputBus directly: a source whose clock runs `ppm` off the render
// clock, 10 ms packets, 10 ms render blocks, `seconds` simulated.
struct DriftResult {
  int64_t drops = 0;
  size_t minFill = SIZE_MAX, maxFill = 0;
  int target = 0;
};
DriftResult runDrift(double ppm, int seconds) {
  musian::InputBus bus(kRate, Engine::kMaxBlock);
  auto b = std::make_unique<FakeCaptureBackend>(kRate, 1, 0);
  FakeCaptureBackend* fake = b.get();
  bus.setBackend(std::move(b), [] {});
  const std::string id = "fake-1";
  EXPECT_EQ(bus.setInput(1, &id, 0, [] {}), 0);
  bus.setCountDrops(true);
  DriftResult r;
  double acc = 0;
  const int steps = seconds * 100;
  for (int i = 0; i < steps; ++i) {
    acc += 480.0 * (1.0 + ppm * 1e-6);
    const int f = static_cast<int>(acc);
    acc -= f;
    fake->last->feed(f);
    bus.pull(480);
    if (i > 3000) {  // after 30 s of settling
      r.minFill = std::min(r.minFill, bus.lastFill(1));
      r.maxFill = std::max(r.maxFill, bus.lastFill(1));
    }
    if (i == 300) bus.resetDrops();  // priming is not a gap
  }
  r.drops = bus.drops();
  r.target = bus.targetFill(1);
  return r;
}
}  // namespace

TEST(Recording, ClockDriftIsAbsorbedOverThirtyMinutes) {
  for (double ppm : {100.0, -100.0}) {
    const DriftResult r = runDrift(ppm, 30 * 60);
    EXPECT_EQ(r.drops, 0) << ppm;  // no underrun, no overflow
    // fill (= latency) stays within the target +- 3 ms
    EXPECT_GE(static_cast<int64_t>(r.minFill), r.target - 144) << ppm;
    EXPECT_LE(static_cast<int64_t>(r.maxFill), r.target + 144) << ppm;
  }
}

TEST(Recording, BacklogAfterExportIsTrimmedToTarget) {
  const fs::path d = tmpDir("backlog");
  Rig r(48000, 1);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  r.run(50);
  const int target = r.e.inputTargetForTest(1);
  EXPECT_LE(static_cast<int>(r.e.inputFillForTest(1)), target + 100);
  // Input keeps arriving while an export owns the renderer (input skipped).
  ASSERT_EQ(r.e.exportStart(u8(d / "x.wav"), 2, 2, 1, 1, false), 0);
  for (int i = 0; i < 150; ++i) r.fake->last->feed(480);
  const auto t0 = std::chrono::steady_clock::now();
  while (r.e.exportState() == musian::ExportJob::kRunning && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(30))
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  ASSERT_EQ(r.e.exportState(), musian::ExportJob::kDone);
  r.run(3);
  EXPECT_LE(static_cast<int>(r.e.inputFillForTest(1)), target + 100);  // monitoring latency back to target
  // Same without an export: a long stall (device closed) is trimmed by the high-water mark.
  for (int i = 0; i < 200; ++i) r.fake->last->feed(480);
  r.run(3);
  EXPECT_LE(static_cast<int>(r.e.inputFillForTest(1)), target + 100);
}

TEST(Recording, UnderrunAndDiscontinuityAreCounted) {
  const fs::path d = tmpDir("underrun");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  r.run(20);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(20);
  EXPECT_EQ(r.e.recordDropped(), 0);
  for (int i = 0; i < 5; ++i) r.e.renderOffline(r.out.data(), kBlock);  // capture stalls: gap
  EXPECT_GT(r.e.recordDropped(), 0);
  const int64_t before = r.e.recordDropped();
  r.fake->last->glitch = true;
  r.run(1);
  EXPECT_GE(r.e.recordDropped(), before + 480);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
}

TEST(Recording, LostInputReopensAndGivesNoEmptyTake) {
  const fs::path d = tmpDir("reopen");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  auto* first = r.fake->last;
  first->unplug();
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();  // the only armed input is dead: nothing to record
  r.run(5);
  r.e.stop();
  r.run(2);
  EXPECT_EQ(r.e.recordState(), 0);
  EXPECT_TRUE(fs::is_empty(d));
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);  // plugged back: a new stream
  EXPECT_TRUE(r.fake->last->healthy());  // the dead source was replaced (same address may be reused)
  r.prefeed(960);
  r.e.play();
  r.run(20);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  EXPECT_EQ(takes(r.e).size(), 1u);
}

TEST(Recording, ResamplerDelayIsInTheOffset) {
  const fs::path d = tmpDir("rsdelay");
  Rig r(44100, 1, 0);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(882);
  r.run(20);
  const int target = r.e.inputTargetForTest(1);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(10);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 1u);
  EXPECT_GT(t[0].offset, target + 10);  // resampler hold adds to the ring age
}

namespace {
// Records an impulse placed after a stretch of 30 blocks that is either
// delivered normally or lost (source stall). Returns {file frame of the
// impulse, take start, dropped}.
struct MarkerRun {
  int64_t frame = -1, start = 0, dropped = 0;
};
MarkerRun markerRun(bool stall, const std::string& name) {
  const fs::path d = tmpDir(name);
  Rig r(48000, 1, 0, 0.0, 0.0);  // silent source: only the impulse
  EXPECT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  EXPECT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  EXPECT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  r.run(20);
  EXPECT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(50);
  for (int i = 0; i < 30; ++i) {
    if (stall) r.fake->last->skip(480);
    else r.fake->last->feed(480);
    r.e.renderOffline(r.out.data(), kBlock);
  }
  r.fake->last->marker = r.fake->last->sourceFrame() + 480 * 20;
  r.run(80);
  MarkerRun m;
  m.dropped = r.e.recordDropped();
  r.e.stop();
  r.run(2);
  EXPECT_EQ(r.waitState(2), 3);
  const auto t = takes(r.e);
  if (t.size() != 1) return m;
  m.start = t[0].start;
  const auto w = wavtest::read(fromU8(t[0].path));
  float best = 0;
  for (size_t i = 0; i < w.floats.size(); ++i)
    if (std::fabs(w.floats[i]) > best) {
      best = std::fabs(w.floats[i]);
      m.frame = static_cast<int64_t>(i);
    }
  return m;
}
}  // namespace

TEST(Recording, StallMidTakeKeepsTimelineAlignedAndIsCounted) {
  const MarkerRun ref = markerRun(false, "stall_ref");
  const MarkerRun st = markerRun(true, "stall");
  ASSERT_GE(ref.frame, 0);
  ASSERT_GE(st.frame, 0);
  EXPECT_EQ(ref.dropped, 0);
  EXPECT_NEAR(static_cast<double>(st.frame), static_cast<double>(ref.frame), 8.0);  // same timeline frame
  EXPECT_GE(st.dropped, 30 * 480 - 8);  // the stall, counted as silent take frames
  EXPECT_LE(st.dropped, 30 * 480 + 480);  // + < one block of cushion re-trim
}

TEST(Recording, PlayRightAfterStopRecordsAgain) {
  const fs::path d = tmpDir("stopplay");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  r.e.play();
  r.run(20);
  // Stop, then Play before any render applies the Stop: Play must wait for
  // the first pass and plan a new one. A helper thread renders meanwhile.
  r.e.stop();
  std::atomic<bool> go{true};
  std::thread audio([&] {
    std::vector<float> o(kBlock * 2);
    while (go) {
      r.e.renderOffline(o.data(), kBlock);
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
  });
  r.e.play();
  go = false;
  audio.join();
  r.run(1);
  ASSERT_EQ(r.e.recordState(), 2);  // a second pass is recording
  r.run(20);
  r.e.stop();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  // The first pass was never read: its take is still queued (not wiped).
  const auto t = takes(r.e);
  ASSERT_EQ(t.size(), 2u);
  EXPECT_EQ(fromU8(t[0].path).filename(), fs::path("Insert 1_1.wav"));
  EXPECT_EQ(fromU8(t[1].path).filename(), fs::path("Insert 1_2.wav"));
  // Read-and-clear: a buffer that holds the list empties the queue.
  EXPECT_FALSE(r.e.recordTakes(SIZE_MAX).empty());
  EXPECT_TRUE(r.e.recordTakes().empty());
}

// The writer of the last take is slow (a drive that wakes up): with Record on
// Play is refused and nothing moves, else it would play without recording.
TEST(Recording, PlayIsRefusedWhileTheLastTakeIsStillWritten) {
  for (const bool countIn : {false, true}) {
    SCOPED_TRACE(countIn);
    const fs::path d = tmpDir(countIn ? "busycount" : "busy");
    Rig r(48000, 1);
    ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
    const std::string id = "fake-1";
    ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
    ASSERT_EQ(r.e.insertArm(1, true), 0);
    r.prefeed(960);
    ASSERT_EQ(r.e.recordSet(true, false), 0);
    EXPECT_EQ(r.e.play(), 0);
    r.run(20);
    ASSERT_EQ(r.e.recordState(), 2);
    r.e.pauseRecordWriterForTest(true);
    r.e.pause();
    r.run(2);
    const int64_t at = r.e.position();
    ASSERT_EQ(r.e.recordSet(true, countIn), 0);
    const auto t0 = std::chrono::steady_clock::now();
    EXPECT_EQ(r.e.play(), Engine::kStillWriting);
    EXPECT_LT(std::chrono::steady_clock::now() - t0, std::chrono::seconds(2));
    r.run(20);
    EXPECT_EQ(r.e.position(), at);
    EXPECT_EQ(r.e.recordTrouble(), 0);

    // With Record off it plays, without waiting for anything.
    ASSERT_EQ(r.e.recordSet(false, false), 0);
    const auto t1 = std::chrono::steady_clock::now();
    EXPECT_EQ(r.e.play(), 0);
    EXPECT_LT(std::chrono::steady_clock::now() - t1, std::chrono::milliseconds(500));
    r.run(20);
    EXPECT_GT(r.e.position(), at);
    r.e.pause();
    r.run(2);

    r.e.pauseRecordWriterForTest(false);
    ASSERT_EQ(r.waitState(2), 3);
    ASSERT_EQ(takes(r.e).size(), 1u);
    ASSERT_EQ(r.e.recordSet(true, countIn), 0);
    EXPECT_EQ(r.e.play(), 0);
    r.run(countIn ? 250 : 20);
    EXPECT_EQ(r.e.recordState(), 2);
    r.e.stop();
    r.run(2);
    ASSERT_EQ(r.waitState(2), 3);
    const auto t = takes(r.e);
    ASSERT_EQ(t.size(), 2u);
    const auto w = wavtest::read(fromU8(t[0].path));
    ASSERT_TRUE(w.ok);
    EXPECT_NEAR(static_cast<double>(w.frames()), 20.0 * kBlock, kBlock);  // the first one as it was
  }
}

// Play plans the next pass before anyone could read how the last one ended.
TEST(Recording, WhatThePassBeforeMetIsKept) {
  const fs::path d = tmpDir("before"), spare = tmpDir("before_spare");
  Rig r(48000, 1);
  r.e.setSpareRecordFolderForTest(spare);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  const auto pass = [&](const fs::path& folder, bool stall) {
    ASSERT_EQ(r.e.setRecordFolder(u8(folder)), 0);
    r.prefeed(960);
    r.e.play();
    r.run(20);
    if (stall)
      for (int k = 0; k < 30; ++k) r.e.renderOffline(r.out.data(), kBlock);
    r.run(5);
    r.e.stop();
    r.run(2);
  };
  EXPECT_EQ(r.e.recordTroubleBefore(), 0);
  pass(d / "gone" / "Takes", true);
  pass(d, false);
  EXPECT_EQ(r.e.recordTroubleBefore(), musian::Recorder::kOtherFolder | Engine::kLostAudio);
  EXPECT_EQ(r.waitState(2), 3);
  EXPECT_EQ(r.e.recordTrouble(), 0);
  pass(d, false);
  EXPECT_EQ(r.e.recordTroubleBefore(), 0);
  EXPECT_EQ(r.waitState(2), 3);
}

TEST(Recording, DiscardDropsLiveAndQueuedTakesKeepsFiles) {
  const fs::path d = tmpDir("discard");
  Rig r(48000, 1);
  ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(r.e.insertArm(1, true), 0);
  r.prefeed(960);
  ASSERT_EQ(r.e.recordSet(true, false), 0);
  for (int k = 0; k < 2; ++k) {  // pass 1 queued, pass 2 live at discard
    r.e.play();
    r.run(10);
    r.e.stop();
    if (k == 0) {
      r.run(2);
      ASSERT_EQ(r.waitState(2), 3);
    }
  }
  r.e.discardRecording();
  r.run(2);
  ASSERT_EQ(r.waitState(2), 3);
  EXPECT_TRUE(r.e.recordTakes().empty());
  EXPECT_TRUE(fs::exists(d / "Insert 1_1.wav"));
  EXPECT_TRUE(fs::exists(d / "Insert 1_2.wav"));
}

TEST(Recording, CountInUsesTheMapTempoAtTheRecordStart) {
  for (const bool song : {true, false}) {
    const fs::path d = tmpDir(song ? "countin_map_song" : "countin_map_pat");
    Rig r(48000, 1);
    ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
    const std::string id = "fake-1";
    ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
    ASSERT_EQ(r.e.insertArm(1, true), 0);
    ASSERT_EQ(r.e.insertMonitor(1, false), 0);
    r.prefeed(960);
    const musian::TempoMap::Point pts[2] = {{0, 120.0, musian::TempoMap::kStep}, {192, 60.0, musian::TempoMap::kStep}};
    ASSERT_EQ(r.e.setTempoMap(pts, 2), 0);  // project 120; 60 BPM from frame 48000
    ASSERT_EQ(r.e.setSongMode(song), 0);
    ASSERT_EQ(r.e.seek(48000), 0);
    ASSERT_EQ(r.e.recordSet(true, true), 0);
    r.e.play();
    // One bar at 60 BPM = 4 s = 400 steps, a click every 100 steps.
    std::vector<int> clicks;
    for (int s = 0; s < 400; ++s)
      if (r.run(1) > 0.05f) clicks.push_back(s);
    EXPECT_EQ(clicks, (std::vector<int>{0, 100, 200, 300}));
    EXPECT_EQ(r.e.recordState(), 1);
    EXPECT_EQ(r.e.position(), 48000);
    r.run(2);
    EXPECT_EQ(r.e.recordState(), 2);
    r.run(5);
    r.e.stop();
    r.run(2);
    ASSERT_EQ(r.waitState(2), 3);
    const auto t = takes(r.e);
    ASSERT_EQ(t.size(), 1u);
    EXPECT_EQ(t[0].start, 48000);
  }
}

TEST(Recording, CountInIsOneBarOfTheSignatureAtTheRecordStart) {
  struct Case {
    int num, den;
    bool map, song;
    std::vector<int> clicks;  // 10 ms steps
    int len;
  };
  // Bar 2 (tick 384) starts the signature; 120 BPM, or 60 from there with a map.
  const Case cases[] = {
      {7, 8, false, true, {0, 25, 50, 75, 100, 125, 150}, 175},
      {7, 8, false, false, {0, 25, 50, 75, 100, 125, 150}, 175},
      {7, 8, true, true, {0, 50, 100, 150, 200, 250, 300}, 350},
      {3, 4, false, true, {0, 50, 100}, 150},
      {2, 2, true, true, {0, 200}, 400},
      {4, 4, false, true, {0, 50, 100, 150}, 200},
  };
  int k = 0;
  for (const Case& c : cases) {
    SCOPED_TRACE(k);
    const fs::path d = tmpDir("countin_sig" + std::to_string(k++));
    Rig r(48000, 1);
    ASSERT_EQ(r.e.setRecordFolder(u8(d)), 0);
    const std::string id = "fake-1";
    ASSERT_EQ(r.e.insertSetInput(1, &id, 0), 0);
    ASSERT_EQ(r.e.insertArm(1, true), 0);
    ASSERT_EQ(r.e.insertMonitor(1, false), 0);
    r.prefeed(960);
    const musian::TempoMap::Point pts[2] = {{0, 120.0, musian::TempoMap::kStep}, {384, 60.0, musian::TempoMap::kStep}};
    if (c.map) {
      ASSERT_EQ(r.e.setTempoMap(pts, 2), 0);
    }
    const musian::TimeSigMap::Sig sigs[2] = {{0, 4, 4}, {384, c.num, c.den}};
    ASSERT_EQ(r.e.setTimeSignatures(sigs, 2), 0);
    ASSERT_EQ(r.e.setSongMode(c.song), 0);
    ASSERT_EQ(r.e.seek(96000), 0);
    ASSERT_EQ(r.e.recordSet(true, true), 0);
    r.e.play();
    std::vector<int> clicks;
    std::vector<int> accents;  // 1500 Hz: 3 cycles in the 2 ms click, else 2
    for (int s = 0; s < c.len; ++s) {
      if (r.run(1) <= 0.05f) continue;
      clicks.push_back(s);
      int turns = 0;
      for (int f = 1; f < 96; ++f) turns += (r.out[static_cast<size_t>(f) * 2] > 0) != (r.out[static_cast<size_t>(f - 1) * 2] > 0);
      if (turns >= 4) accents.push_back(s);
    }
    EXPECT_EQ(clicks, c.clicks);
    EXPECT_EQ(accents, std::vector<int>{0});
    EXPECT_EQ(r.e.recordState(), 1);
    EXPECT_EQ(r.e.position(), 96000);
    r.run(2);
    EXPECT_EQ(r.e.recordState(), 2);
    r.e.stop();
    r.run(2);
    ASSERT_EQ(r.waitState(2), 3);
  }
}

// The input heard with the song's first frame lands on it, wherever in a
// callback the count-in ends.
TEST(RecordingCountIn, TakesAlignToTheFrameWithAnyTempoAndCallback) {
  int inside = 0;
  for (int block : {64, 480, 1056, 5000})
    for (double bpm : {120.0, 117.0, 133.0, 97.0})
      for (bool map : {false, true}) {
        double reference = 0;
        for (bool countIn : {false, true}) {
          SCOPED_TRACE(std::to_string(block) + " / " + std::to_string(bpm) + (map ? " map" : "") + (countIn ? " count-in" : ""));
          const fs::path dir = tmpDir("align");
          Engine e(kRate, nullptr);
          auto b = std::make_unique<FakeCaptureBackend>(kRate, 1, 0);
          FakeCaptureBackend* fake = b.get();
          e.setCaptureBackend(std::move(b));
          e.setRecordFolder(u8(dir));
          const std::string id = "fake-1";
          ASSERT_EQ(e.insertSetInput(1, &id, 0), 0);
          fake->last->ramp = true;
          ASSERT_EQ(e.setBpm(bpm), 0);
          const musian::TempoMap::Point pts[] = {{0, bpm, 0}, {96, bpm * 1.3, 0}, {400, bpm, 1}};
          if (map) ASSERT_EQ(e.setTempoMap(pts, 3), 0);
          e.setSongMode(true);
          e.insertArm(1, true);
          e.insertMonitor(1, false);
          std::vector<float> out(static_cast<size_t>(block) * 2);
          int64_t rendered = 0;
          const auto step = [&] {
            fake->last->feed(block);
            e.renderOffline(out.data(), block);
            rendered += block;
          };
          fake->last->feed(2 * block);
          while (rendered < 60000) step();
          e.recordSet(true, countIn);
          e.play();
          for (int i = 0; i < 5000 && e.position() == 0; ++i) step();
          const int64_t start = rendered - e.position();
          inside += countIn && start % block != 0;
          for (int i = 0; i < 20; ++i) step();
          e.stop();
          step();
          for (int i = 0; i < 2000 && e.recordState() == 2; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(2));
          const auto t = takes(e);
          ASSERT_EQ(t.size(), 1u);
          EXPECT_EQ(t[0].start, 0);
          const wavtest::Wav w = wavtest::read(t[0].path);
          ASSERT_GT(static_cast<int64_t>(w.floats.size()), t[0].offset);
          // Input frame at the clip's start, against the output frame it plays at.
          const double off = static_cast<double>(w.floats[static_cast<size_t>(t[0].offset)]) * 1e6 - static_cast<double>(start);
          if (!countIn) reference = off;
          else EXPECT_NEAR(off, reference, 1.0);  // the drift correction reads between frames
        }
      }
  EXPECT_GT(inside, 10);  // most count-ins ended inside a callback
}
