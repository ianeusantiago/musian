// MIDI input (plan 30): devices, timing, pedal, wheel and count-in, with a
// fake backend and a fake audio device on a clock the test sets.
#include <gtest/gtest.h>

#include <atomic>
#include <cmath>
#include <functional>
#include <memory>
#include <thread>
#include <set>
#include <vector>

#include "engine.h"
#include "platform/fake_capture.h"
#include "platform/fake_capture.h"
#include "platform/fake_midi.h"
#include "platform/midi_port_path.h"
#include "test_dir.h"
#include "wav_test_util.h"

using musian::Engine;
using musian::FakeMidiBackend;
using musian::Instrument;
using musian::LiveStamp;

namespace {
constexpr int kRate = 48000;
constexpr int kLatency = 700;

std::function<void()> duringOpen;  // callbacks before open() returns

struct ClockedDevice : musian::AudioDevice {
  std::function<void(float*, int)>* sink;
  explicit ClockedDevice(std::function<void(float*, int)>* s) : sink(s) {}
  bool open(int, std::function<void(float*, int)> cb) override {
    *sink = std::move(cb);
    if (duringOpen) duringOpen();
    duringOpen = nullptr;
    return true;
  }
  void close() override { *sink = nullptr; }
  int bufferFrames() const override { return kLatency; }
};

class MidiInTest : public ::testing::Test {
 protected:
  MidiInTest() : eng(kRate, [this] { return std::make_unique<ClockedDevice>(&sink); }) {
    auto b = std::make_unique<FakeMidiBackend>();
    midi = b.get();
    eng.setMidiBackend(std::move(b));
    eng.setLiveClockForTest([this] { return now(); });
  }
  int64_t now() const { return at(static_cast<double>(played)); }
  // Steady-clock time of device frame f (an arbitrary origin).
  static int64_t at(double f) { return 5'000'000'000 + std::llround(f * 1e9 / kRate); }
  void start() {
    ASSERT_EQ(eng.startDevice(), 0);
    block(480);  // what waited before the first callback is stale
  }
  // One device callback of n frames.
  void block(int n) {
    std::vector<float> b(static_cast<size_t>(n) * 2);
    sink(b.data(), n);
    out.insert(out.end(), b.begin(), b.end());
    played += n;
  }
  std::vector<LiveStamp> poll(int type = 0) {
    std::vector<LiveStamp> all(5000), some;
    all.resize(static_cast<size_t>(eng.midiPoll(all.data(), 5000)));
    for (const auto& e : all)
      if (type == 0 || e.type == type) some.push_back(e);
    return some;
  }
  // First frame from `from` that sounds, -1 none.
  int64_t onset(int64_t from = 0) const {
    for (size_t f = static_cast<size_t>(from); f < out.size() / 2; ++f)
      if (out[f * 2] != 0.f || out[f * 2 + 1] != 0.f) return static_cast<int64_t>(f);
    return -1;
  }
  float peak(int64_t from) const {
    float m = 0.f;
    for (size_t i = static_cast<size_t>(from) * 2; i < out.size(); ++i) m = std::max(m, std::fabs(out[i]));
    return m;
  }
  double freq(int64_t from) const {  // rising zero crossings to the end
    double first = -1, last = -1;
    int n = 0;
    for (size_t f = static_cast<size_t>(from) + 1; f < out.size() / 2; ++f) {
      const double a = out[(f - 1) * 2], b = out[f * 2];
      if (!(a < 0 && b >= 0)) continue;
      last = static_cast<double>(f - 1) + a / (a - b);
      if (first < 0) first = last;
      else ++n;
    }
    return n > 0 ? kRate * n / (last - first) : 0.0;
  }
  void quiet() {
    for (int i = 0; i < 100; ++i) block(4096);
    const int64_t from = played;
    block(4096);
    EXPECT_EQ(peak(from), 0.f);
  }
  int keys(int instrument = Instrument::kTriOsc) {
    const int ch = eng.addInstrumentChannel(instrument);
    EXPECT_EQ(eng.midiSetTarget(ch), 0);
    handle = eng.midiInOpen("keys");
    EXPECT_GT(handle, 0);
    return ch;
  }

  std::function<void(float*, int)> sink;
  int64_t played = 0;
  std::vector<float> out;
  FakeMidiBackend* midi = nullptr;
  int handle = 0;
  Engine eng;
};
}  // namespace

// Notes keep their distance to the frame and carry the position that was
// heard, whatever the buffer.
TEST_F(MidiInTest, NotesKeepTheirTimingWithAnyBuffer) {
  for (int n : {128, 480, 2048, 6000}) {
    SCOPED_TRACE(n);
    eng.stopDevice();
    eng.stop();
    std::vector<float> flush(200000);
    eng.renderOffline(flush.data(), 100000);
    poll();
    out.clear();
    played = 0;
    const int ch = keys(Instrument::kKick);
    start();
    while (played < 12000) block(n);
    eng.play();
    const int64_t from = played;
    const double hits[] = {9001.0, 9100.0, 13333.0, 13334.0, 20017.0};
    size_t k = 0;
    while (played < from + 40000) {
      for (; k < std::size(hits) && from + hits[k] <= static_cast<double>(played); ++k)
        midi->send("keys", 0x90, 60 + static_cast<int>(k), 100, at(static_cast<double>(from) + hits[k]));
      block(n);
    }
    const auto ev = poll(LiveStamp::kNoteOn);
    ASSERT_EQ(ev.size(), std::size(hits));
    for (size_t i = 0; i < ev.size(); ++i) {
      EXPECT_EQ(ev[i].frame, static_cast<int64_t>(hits[i]) - kLatency);
      EXPECT_EQ(ev[i].clock - ev[0].clock, static_cast<int64_t>(hits[i] - hits[0]));
      EXPECT_EQ(ev[i].channel, ch);
      EXPECT_EQ(ev[i].device, handle);
      EXPECT_NEAR(ev[i].value, 100.0 / 127.0, 1e-6);
    }
    EXPECT_NEAR(static_cast<double>(onset() - from), hits[0] + n, 2.0);
    EXPECT_EQ(eng.midiInClose(handle), 0);
  }
}

// Heard before the loop end, played after the engine wrapped.
TEST_F(MidiInTest, LatencyReachesBackThroughTheLoop) {
  keys();
  ASSERT_EQ(eng.setPatternLength(1), 0);  // 6000 frames
  start();
  eng.play();
  const int64_t from = played;
  while (played < from + 6240) block(480);
  midi->send("keys", 0x90, 60, 100, at(static_cast<double>(from) + 6200));
  midi->send("keys", 0x80, 60, 0, at(static_cast<double>(from) + 6230));
  block(480);
  while (played < from + 7680) block(480);
  midi->send("keys", 0x90, 61, 100, at(static_cast<double>(from) + 7000));
  block(480);
  const auto ev = poll();
  ASSERT_EQ(ev.size(), 3u);
  EXPECT_EQ(ev[0].frame, 6200 - kLatency);
  EXPECT_EQ(ev[1].frame, 6230 - kLatency);
  EXPECT_EQ(ev[2].frame, 7000 - kLatency - 6000);
  EXPECT_EQ(ev[2].pass, ev[0].pass + 1);
}

TEST_F(MidiInTest, CallbackJitterIsSmoothed) {
  keys(Instrument::kKick);
  start();
  eng.play();
  double worst = 0;
  for (int i = 0; i < 400; ++i) {
    const double t = static_cast<double>(played) - 200;
    const double late = i % 5 == 0 ? 72 : 0;  // 1.5 ms
    if (i > 100 && i % 9 == 0) midi->send("keys", 0x90, 60, 100, at(t));
    eng.setLiveClockForTest([this, late] { return at(static_cast<double>(played) + late); });
    block(480);
    if (i > 100 && i % 9 == 0) {
      block(480);
      for (const auto& e : poll(LiveStamp::kNoteOn))
        worst = std::max(worst, std::fabs(static_cast<double>(e.clock) - t));
    }
  }
  EXPECT_GT(worst, 0);
  EXPECT_LT(worst, 40);  // under 1 ms
}

TEST_F(MidiInTest, TwoDevicesHoldTheSameKeyApart) {
  keys(Instrument::kSynth);
  const int pads = eng.midiInOpen("pads");
  ASSERT_GT(pads, 0);
  EXPECT_NE(pads, handle);
  EXPECT_EQ(eng.midiInOpen("pads"), pads);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  midi->send("pads", 0x90, 60, 100, now());
  block(480);
  block(480);
  midi->send("keys", 0x80, 60, 0, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 1);
  for (int i = 0; i < 100; ++i) block(4096);
  const int64_t from = played;
  block(4096);
  EXPECT_GT(peak(from), 0.01f);
  midi->send("pads", 0x90, 60, 0, now());  // velocity 0 = off
  quiet();
  const auto off = poll(LiveStamp::kNoteOff);
  ASSERT_EQ(off.size(), 2u);
  EXPECT_EQ(off[0].device, handle);
  EXPECT_EQ(off[1].device, pads);
}

TEST_F(MidiInTest, PedalHoldsUntilItComesUp) {
  keys(Instrument::kSynth);
  start();
  midi->send("keys", 0xB0, 64, 127, now());
  midi->send("keys", 0x90, 60, 100, now());
  midi->send("keys", 0x90, 64, 100, now());
  block(480);
  midi->send("keys", 0x80, 60, 0, now());
  for (int i = 0; i < 100; ++i) block(4096);
  int64_t from = played;
  block(4096);
  EXPECT_GT(peak(from), 0.01f);
  EXPECT_TRUE(poll(LiveStamp::kNoteOff).empty());
  midi->send("keys", 0x90, 60, 100, now());  // hit again under the pedal
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 2);
  midi->send("keys", 0x80, 60, 0, now());
  midi->send("keys", 0xB1, 64, 0, now());  // another channel's pedal
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 2);
  midi->send("keys", 0xB0, 64, 0, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 1);  // the key still down
  midi->send("keys", 0x80, 64, 0, now());
  quiet();
}

TEST_F(MidiInTest, UnplugAndCloseLetGo) {
  keys(Instrument::kSynth);
  start();
  for (int how = 0; how < 2; ++how) {
    SCOPED_TRACE(how);
    midi->send("keys", 0xB0, 64, 127, now());
    midi->send("keys", 0xE0, 0, 127, now());
    midi->send("keys", 0x90, 60, 100, now());
    block(480);
    block(480);
    EXPECT_EQ(eng.liveHeldForTest(), 1);
    if (how == 0) {
      EXPECT_EQ(eng.midiInClose(handle), 0);
    } else {
      midi->unplug("keys");
      EXPECT_EQ(eng.midiInCount(), 1);
    }
    EXPECT_FALSE(midi->isOpen("keys"));
    EXPECT_EQ(eng.midiInState(handle), 0);
    quiet();
    const auto off = poll(LiveStamp::kNoteOff);
    ASSERT_EQ(off.size(), 1u);
    EXPECT_TRUE(off[0].forced);
    if (how == 0) {
      const int old = handle;
      handle = eng.midiInOpen("keys");
      EXPECT_GT(handle, old);
      EXPECT_EQ(eng.midiInState(handle), 1);
    } else {
      EXPECT_EQ(eng.midiInOpen("keys"), musian::MidiInBackend::kMissing);
    }
  }
}

// Unplugged while nobody lists the devices: reading the events notices.
TEST_F(MidiInTest, PollNoticesALostDevice) {
  keys(Instrument::kSynth);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  block(480);
  block(480);
  midi->unplug("keys");
  poll();
  quiet();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
}

TEST_F(MidiInTest, WheelBendsAndComesBack) {
  keys();
  start();
  midi->send("keys", 0x90, 69, 127, now());
  block(480);
  const auto pitchNow = [&] {
    block(4096);
    const int64_t from = played;
    for (int i = 0; i < 6; ++i) block(4096);
    return freq(from);
  };
  EXPECT_NEAR(pitchNow(), 440.0, 0.5);
  midi->send("keys", 0xE0, 127, 127, now());
  EXPECT_NEAR(pitchNow(), 440.0 * std::exp2(2.0 / 12.0), 0.5);
  EXPECT_EQ(eng.midiInConfig(handle, 1, 12.f), 0);
  midi->send("keys", 0xE0, 0, 0, now());
  EXPECT_NEAR(pitchNow(), 220.0, 0.5);
  midi->send("keys", 0xE0, 0, 64, now());
  EXPECT_NEAR(pitchNow(), 440.0, 0.5);
  const auto bend = poll(LiveStamp::kPitchBend);
  ASSERT_EQ(bend.size(), 3u);
  EXPECT_EQ(bend[0].value, 1.f);
  EXPECT_EQ(bend[1].value, -1.f);
  EXPECT_EQ(bend[2].value, 0.f);
  EXPECT_EQ(eng.midiInConfig(handle, 3, 2.f), -1);
  EXPECT_EQ(eng.midiInConfig(handle, 1, 25.f), -1);
  EXPECT_EQ(eng.midiInConfig(handle + 50, 1, 2.f), -1);
}

// A bent wheel, a pedal and a key held down stay out of an export.
TEST_F(MidiInTest, WheelStaysOutOfAnExport) {
  const int ch = keys(Instrument::kTriOsc);
  const int32_t at0 = 0, len = 200;
  const uint8_t pitch = 69;
  const float vel = 1.f;
  ASSERT_EQ(eng.setChannelNotes(ch, &at0, &len, &pitch, &vel, nullptr, 1), 0);
  const auto dir = processTempDir();
  const auto exported = [&](const char* name) {
    const std::string path = (dir / name).string();
    EXPECT_EQ(eng.exportStart(path, 2, 2, 1, 1, false), 0);
    while (eng.exportState() == 1) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    return wavtest::read(path).floats;
  };
  const auto clean = exported("clean.wav");
  start();
  midi->send("keys", 0xB0, 64, 127, now());
  midi->send("keys", 0x90, 60, 100, now());
  midi->send("keys", 0xE0, 0, 127, now());
  for (int i = 0; i < 4; ++i) block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 1);
  EXPECT_EQ(exported("bent.wav"), clean);
  EXPECT_FALSE(clean.empty());
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  quiet();
}

TEST_F(MidiInTest, CurvesControllersAndNoTarget) {
  keys();
  start();
  for (int curve : {0, 1, 2}) {
    EXPECT_EQ(eng.midiInConfig(handle, curve, 2.f), 0);
    midi->send("keys", 0x90, 60, 64, now());
    midi->send("keys", 0x80, 60, 0, now());
    block(480);
    block(480);
  }
  auto on = poll(LiveStamp::kNoteOn);
  ASSERT_EQ(on.size(), 3u);
  EXPECT_GT(on[0].value, on[1].value);
  EXPECT_NEAR(on[1].value, 64.0 / 127.0, 1e-6);
  EXPECT_LT(on[2].value, on[1].value);
  quiet();
  EXPECT_EQ(eng.midiSetTarget(0), 0);
  EXPECT_EQ(eng.midiSetTarget(77), Engine::kUnknownTrack);
  const int64_t from = played;
  midi->send("keys", 0x93, 60, 64, now());
  midi->send("keys", 0xB3, 74, 127, now());
  midi->send("keys", 0xD3, 127, 0, now());
  block(480);
  block(480);
  midi->send("keys", 0x83, 60, 0, now());
  block(480);
  block(480);
  EXPECT_EQ(peak(from), 0.f);
  const auto ev = poll();
  ASSERT_GE(ev.size(), 4u);
  const auto& cc = ev[ev.size() - 3];
  const auto& pressure = ev[ev.size() - 2];
  EXPECT_EQ(ev[ev.size() - 4].type, LiveStamp::kNoteOn);
  EXPECT_EQ(ev[ev.size() - 4].channel, 0);
  EXPECT_EQ(cc.type, LiveStamp::kController);
  EXPECT_EQ(cc.data, 74);
  EXPECT_EQ(cc.value, 1.f);
  EXPECT_EQ(cc.midiChannel, 3);
  EXPECT_EQ(pressure.type, LiveStamp::kPressure);
  EXPECT_EQ(pressure.value, 1.f);
  EXPECT_EQ(ev.back().type, LiveStamp::kNoteOff);
}

// Two keyboards of one model: the list renumbers when one leaves, what is open
// stays with its port.
TEST_F(MidiInTest, IdenticalKeyboardsKeepTheirPorts) {
  midi->list = {{"Keys", "Keys", "usb-a"}, {"Keys#2", "Keys", "usb-b"}};
  const int a = eng.midiInOpen("Keys"), b = eng.midiInOpen("Keys#2");
  ASSERT_GT(a, 0);
  ASSERT_GT(b, 0);
  ASSERT_NE(a, b);
  const auto handleOf = [&](int i) {
    musian::MidiInInfo d;
    int h = -1;
    EXPECT_EQ(eng.midiInInfo(i, &d, &h), 0);
    return h;
  };
  midi->unplug("usb-a");
  midi->list = {{"Keys", "Keys", "usb-b"}};  // the second is now the only one
  EXPECT_EQ(eng.midiInCount(), 1);
  EXPECT_EQ(eng.midiInState(a), 0);
  EXPECT_EQ(eng.midiInState(b), 1);
  EXPECT_EQ(handleOf(0), b);
  EXPECT_EQ(eng.midiInOpen("Keys"), b);
  midi->list = {{"Keys", "Keys", "usb-b"}, {"Keys#2", "Keys", "usb-a"}};  // the first comes back second
  EXPECT_EQ(eng.midiInCount(), 2);
  EXPECT_EQ(handleOf(0), b);
  EXPECT_EQ(handleOf(1), 0);
  const int again = eng.midiInOpen("Keys#2");
  EXPECT_GT(again, b);
  EXPECT_EQ(handleOf(1), again);
}

// One device with two inputs may give both the same path: the name tells them
// apart. Here two such devices.
TEST_F(MidiInTest, TwoInputsOnOnePath) {
  midi->list = {{"X", "X", "usb-a"}, {"MIDIIN2 (X)", "MIDIIN2 (X)", "usb-a"}, {"X#2", "X", "usb-b"},
                {"MIDIIN2 (X)#2", "MIDIIN2 (X)", "usb-b"}};
  EXPECT_EQ(eng.midiInCount(), 4);
  std::vector<int> h;
  for (const auto& d : midi->list) h.push_back(eng.midiInOpen(d.id));
  const auto check = [&](std::vector<int> want) {
    ASSERT_EQ(eng.midiInCount(), static_cast<int>(want.size()));
    for (int i = 0; i < static_cast<int>(want.size()); ++i) {
      musian::MidiInInfo d;
      int got = -1;
      EXPECT_EQ(eng.midiInInfo(i, &d, &got), 0);
      EXPECT_EQ(got, want[static_cast<size_t>(i)]) << d.id;
    }
  };
  EXPECT_EQ(std::set<int>(h.begin(), h.end()).size(), 4u);
  check(h);
  for (size_t i = 0; i < 4; ++i) EXPECT_EQ(eng.midiInOpen(midi->list[i].id), h[i]);
  start();
  midi->send("usb-a|MIDIIN2 (X)", 0xB0, 1, 64, now());
  block(480);
  block(480);
  const auto ev = poll(LiveStamp::kController);
  ASSERT_EQ(ev.size(), 1u);
  EXPECT_EQ(ev[0].device, h[1]);
  midi->unplug("usb-a");
  midi->list = {{"X", "X", "usb-b"}, {"MIDIIN2 (X)", "MIDIIN2 (X)", "usb-b"}};
  check({h[2], h[3]});
}

// A device that delivers late does not stamp before what the other played,
// whatever the buffer.
TEST_F(MidiInTest, TheClockDoesNotGoBackForALateDevice) {
  keys(Instrument::kSynth);
  ASSERT_GT(eng.midiInOpen("pads"), 0);
  start();
  int64_t last = 0;
  for (const int n : {64, 64, 64, 480, 64, 2048, 64, 64, 4096, 256}) {
    midi->send("keys", 0x90, 60, 100, at(static_cast<double>(played) - 1));
    midi->send("keys", 0x80, 60, 0, at(static_cast<double>(played) - 1));
    midi->send("pads", 0xB0, 1, 1, at(static_cast<double>(played) - 5000));
    eng.livePanic();
    block(n);
    for (const auto& e : poll()) {
      EXPECT_GE(e.clock, last);
      last = e.clock;
    }
  }
}

// An audio input that stalls is no loss to a pass that takes no audio.
TEST(RecordingCountIn, NoDropsWithoutAudioTakes) {
  Engine e(48000, nullptr);
  auto b = std::make_unique<musian::FakeCaptureBackend>(48000, 1, 0);
  auto* fake = b.get();
  e.setCaptureBackend(std::move(b));
  const std::string id = "fake-1";
  ASSERT_EQ(e.insertSetInput(1, &id, 0), 0);
  e.insertArm(1, true);
  e.recordSetNotes(true);
  e.recordSetAudio(false);
  std::vector<float> out(960);
  const auto step = [&](bool feed) {
    if (feed) fake->last->feed(480);
    e.renderOffline(out.data(), 480);
  };
  for (int i = 0; i < 30; ++i) step(true);
  e.recordSet(true, false);
  e.play();
  for (int i = 0; i < 60; ++i) step(i < 5);
  EXPECT_EQ(e.recordState(), 2);
  EXPECT_EQ(e.recordDropped(), 0);
  e.stop();
}

// Out and in again between two scans: the port is in the list as before, the
// open input is dead.
TEST_F(MidiInTest, ReplugBetweenScansLetsGo) {
  keys(Instrument::kSynth);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 1);
  midi->replug("keys");
  poll();  // no scan needed
  quiet();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  EXPECT_EQ(eng.midiInState(handle), 0);
  EXPECT_EQ(eng.midiInCount(), 2);
  EXPECT_GT(eng.midiInOpen("keys"), handle);
}

TEST(MidiPortPath, SameDeviceWhateverTheInterface) {
  using musian::sameMidiDevice;
  const std::wstring winmm = L"\\\\?\\usb#vid_1111&pid_22&mi_01#7&1&0&0001#{6994ad04-93ef-11d0-a3cc-00a0c9223196}\\global";
  EXPECT_TRUE(sameMidiDevice(winmm, winmm));
  EXPECT_TRUE(sameMidiDevice(winmm, L"\\\\?\\USB#VID_1111&PID_22&MI_01#7&1&0&0001#{65E8773D-8F56-11D0-A3B9-00A0C9223196}\\midi"));
  EXPECT_FALSE(sameMidiDevice(winmm, L"\\\\?\\usb#vid_1111&pid_22&mi_01#7&2&0&0001#{6994ad04-93ef-11d0-a3cc-00a0c9223196}\\global"));
  EXPECT_FALSE(sameMidiDevice(L"", L""));
  EXPECT_FALSE(sameMidiDevice(winmm, L""));
}

// Lost in a full queue: whatever could have ended something lets go.
TEST_F(MidiInTest, PedalAndAllNotesOffLostInAFullQueue) {
  keys(Instrument::kSynth);
  start();
  for (const int cc : {64, 123, 120, 121}) {
    SCOPED_TRACE(cc);
    midi->send("keys", 0xB0, 64, 127, now());
    midi->send("keys", 0x90, 60, 100, now());
    block(480);
    block(480);
    midi->send("keys", 0x80, 60, 0, now());  // the pedal keeps it
    block(480);
    block(480);
    ASSERT_EQ(eng.liveHeldForTest(), 1);
    for (int i = 0; i < 1100; ++i) midi->send("keys", 0xB0, 1, i % 128, now());
    midi->send("keys", 0xB0, cc, 0, now());
    block(480);
    block(480);
    EXPECT_EQ(eng.liveHeldForTest(), 0);
    midi->send("keys", 0x90, 62, 100, now());  // and the pedal is up
    midi->send("keys", 0x80, 62, 0, now());
    block(480);
    block(480);
    EXPECT_EQ(eng.liveHeldForTest(), 0);
  }
  quiet();
}

// Pedal and wheel do not outlive their device, nor a panic.
TEST_F(MidiInTest, PedalAndWheelStartOver) {
  keys(Instrument::kTriOsc);
  start();
  for (int how = 0; how < 3; ++how) {
    SCOPED_TRACE(how);
    midi->send("keys", 0xB0, 64, 127, now());
    midi->send("keys", 0x90, 69, 100, now());
    midi->send("keys", 0xE0, 0, 0, now());
    block(480);
    block(480);
    if (how == 0) eng.livePanic();
    if (how == 1) eng.midiInClose(handle);
    if (how == 2) midi->replug("keys");
    poll();
    block(480);
    block(480);
    EXPECT_EQ(eng.liveHeldForTest(), 0);
    if (how > 0) handle = eng.midiInOpen("keys");  // the same slot
    quiet();
    midi->send("keys", 0x90, 69, 127, now());
    block(4096);
    block(4096);
    const int64_t from = played;
    for (int i = 0; i < 6; ++i) block(4096);
    EXPECT_NEAR(freq(from), 440.0, 0.5);
    midi->send("keys", 0x80, 69, 0, now());
    block(480);
    block(480);
    EXPECT_EQ(eng.liveHeldForTest(), 0);
    quiet();
  }
}

TEST_F(MidiInTest, OneKeyOnTwoMidiChannels) {
  keys(Instrument::kSynth);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  midi->send("keys", 0x91, 60, 100, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 2);
  midi->send("keys", 0x80, 60, 0, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 1);
  const auto off = poll(LiveStamp::kNoteOff);
  ASSERT_EQ(off.size(), 1u);
  EXPECT_EQ(off[0].midiChannel, 0);
  midi->send("keys", 0x81, 60, 0, now());
  quiet();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
}

// Messages of one device keep their order, even if its clock slips back.
TEST_F(MidiInTest, OrderWithinADevice) {
  keys(Instrument::kSynth);
  start();
  const double t = static_cast<double>(played);
  midi->send("keys", 0x90, 60, 100, at(t - 50));
  midi->send("keys", 0x80, 60, 0, at(t - 90));
  midi->send("keys", 0x90, 61, 100, at(t - 60));
  midi->send("keys", 0xE0, 0, 127, at(t - 59));
  midi->send("keys", 0x80, 61, 0, at(t - 58));
  block(480);
  block(480);
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  std::vector<int> types;
  for (const auto& e : poll()) types.push_back(e.type);
  EXPECT_EQ(types, (std::vector<int>{LiveStamp::kNoteOn, LiveStamp::kNoteOff, LiveStamp::kNoteOn, LiveStamp::kPitchBend,
                                     LiveStamp::kNoteOff}));
}

// A note that Stop ends is as long as it sounded, and what was played before
// Stop but comes after it does not go back in time.
TEST_F(MidiInTest, TheClockNeverGoesBack) {
  keys(Instrument::kSynth);
  const int pads = eng.midiInOpen("pads");
  ASSERT_GT(pads, 0);
  start();
  eng.play();
  int64_t last = 0;
  for (int i = 0; i < 40; ++i) {
    const double t = static_cast<double>(played);
    midi->send("keys", 0x90, 60, 100, at(t - 900));
    midi->send("pads", 0xE0, i, 70, at(t - 700));
    midi->send("pads", 0x90, 61, 100, at(t - 690));
    midi->send("keys", 0x80, 60, 0, at(t - 100));
    if (i % 3 == 0) eng.stop();
    if (i % 3 == 1) eng.play();
    if (i % 7 == 0) eng.livePanic();
    if (i % 5 == 0) midi->send("pads", 0x80, 61, 0, at(t - 10));
    block(1056);
    for (const auto& e : poll()) {
      EXPECT_GE(e.clock, last);
      last = e.clock;
    }
  }
}

TEST_F(MidiInTest, StopEndsANoteAtTheLengthItSounded) {
  keys(Instrument::kTriOsc);
  start();
  eng.play();
  for (int i = 0; i < 4; ++i) block(1056);
  const int64_t from = played;
  midi->send("keys", 0x90, 60, 100, at(static_cast<double>(played) - 500));
  block(1056);
  block(1056);
  eng.stop();
  block(1056);
  const auto ev = poll();
  ASSERT_EQ(ev.size(), 2u);
  EXPECT_NEAR(static_cast<double>(ev[1].clock - ev[0].clock), static_cast<double>(from + 2 * 1056 - onset(from)), 2.0);
}

// The first callbacks run while the device opens: they know its latency too.
TEST_F(MidiInTest, LatencyIsKnownFromTheFirstCallback) {
  keys();
  duringOpen = [this] {
    for (int i = 0; i < 3; ++i) block(480);
    midi->send("keys", 0x90, 60, 100, at(static_cast<double>(played) - 10));
    block(480);
    block(480);
  };
  eng.play();
  ASSERT_EQ(eng.startDevice(), 0);
  const auto ev = poll(LiveStamp::kNoteOn);
  ASSERT_EQ(ev.size(), 1u);
  EXPECT_EQ(ev[0].frame, 1430 - kLatency);
}

// The key held while the selection moves on ends on the channel it plays.
TEST_F(MidiInTest, TargetChangeWhileHeld) {
  const int a = keys(Instrument::kSynth);
  const int b = eng.addInstrumentChannel(Instrument::kSynth);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  block(480);
  block(480);
  EXPECT_EQ(eng.midiSetTarget(b), 0);
  midi->send("keys", 0x80, 60, 0, now());
  quiet();
  const auto off = poll(LiveStamp::kNoteOff);
  ASSERT_EQ(off.size(), 1u);
  EXPECT_EQ(off[0].channel, a);
}

TEST_F(MidiInTest, FullQueueLosesTheNoteOffButNotTheRelease) {
  keys(Instrument::kSynth);
  start();
  midi->send("keys", 0x90, 60, 100, now());
  block(480);
  block(480);
  for (int i = 0; i < 2000; ++i) midi->send("keys", 0xB0, 1, i % 128, now());
  midi->send("keys", 0x80, 60, 0, now());
  EXPECT_GT(eng.midiDropped(), 900);
  quiet();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  EXPECT_EQ(poll(LiveStamp::kController).size(), 1023u);
}

// Keys pressed while the device was closed do not burst out when it opens.
TEST_F(MidiInTest, StaleKeysAreDroppedWhenTheDeviceStarts) {
  keys(Instrument::kKick);
  for (int i = 0; i < 20; ++i) midi->send("keys", 0x90, 40 + i, 100, now());
  start();
  for (int i = 0; i < 20; ++i) block(480);
  EXPECT_EQ(peak(0), 0.f);
  EXPECT_EQ(eng.midiDropped(), 0);
  EXPECT_TRUE(poll().empty());
}

// Count-in without any armed input, for notes alone.
TEST_F(MidiInTest, CountInStampsCountBackFromTheStart) {
  keys();
  start();
  eng.recordSet(true, true);
  eng.play();
  for (int i = 0; i < 10; ++i) block(480);
  EXPECT_EQ(eng.recordState(), 0);  // as before: nothing to record
  EXPECT_GT(eng.position(), 0);
  eng.stop();
  block(480);

  EXPECT_EQ(eng.recordSetNotes(true), 0);
  ASSERT_EQ(eng.setBpm(133.0), 0);  // the bar ends inside a block
  eng.play();
  const int64_t from = played;
  block(480);
  EXPECT_EQ(eng.recordState(), 1);
  const int64_t bar = std::llround(4 * 60.0 * kRate / 133.0);
  ASSERT_NE(bar % 480, 0);
  while (played + 480 <= from + bar) block(480);
  midi->send("keys", 0x90, 60, 100, at(static_cast<double>(from + bar) - 900 + kLatency - 480));
  block(480);
  block(480);
  while (played < from + bar + 5000) block(480);
  midi->send("keys", 0x90, 62, 100, at(static_cast<double>(from + bar) + 1000 + kLatency));
  block(480);
  EXPECT_EQ(eng.recordState(), 2);
  const auto ev = poll(LiveStamp::kNoteOn);
  ASSERT_EQ(ev.size(), 2u);
  EXPECT_EQ(ev[0].state, LiveStamp::kLeadIn);
  EXPECT_EQ(ev[0].frame, -900 - 480);
  EXPECT_NEAR(ev[0].tick, (-900 - 480) / (60.0 * kRate / 133.0) * 96, 0.01);
  EXPECT_EQ(ev[1].state, LiveStamp::kPlaying);
  EXPECT_EQ(ev[1].frame, 1000);
  EXPECT_EQ(ev[1].pass, ev[0].pass);
  eng.stop();
  block(480);
  for (int i = 0; i < 500 && eng.recordState() != 3; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(2));
  EXPECT_EQ(eng.recordState(), 3);
  EXPECT_EQ(eng.recordTakes(), "");
}

// Where the song ran while notes are recorded: one mark per stretch.
TEST_F(MidiInTest, TransportMarksTellEveryStretch) {
  keys();
  ASSERT_EQ(eng.setPatternLength(1), 0);  // 6000 frames
  start();
  eng.play();
  for (int i = 0; i < 30; ++i) block(480);
  EXPECT_TRUE(poll().empty());  // not asked for
  eng.stop();
  block(480);
  poll();
  EXPECT_EQ(eng.recordSetNotes(true), 0);
  eng.play();
  for (int i = 0; i < 15; ++i) block(480);  // 7200: one wrap
  ASSERT_EQ(eng.seek(3000), 0);
  block(480);
  eng.stop();
  block(480);
  block(480);
  const auto ev = poll();
  ASSERT_EQ(ev.size(), 4u);
  const int64_t frame[] = {0, 0, 3000};
  const int64_t length[] = {6000, 1200, 480};
  for (size_t i = 0; i < 3; ++i) {
    SCOPED_TRACE(i);
    EXPECT_EQ(ev[i].type, LiveStamp::kTransport);
    EXPECT_EQ(ev[i].state, LiveStamp::kPlaying);
    EXPECT_EQ(ev[i].pattern, 1);
    EXPECT_EQ(ev[i].frame, frame[i]);
    EXPECT_EQ(ev[i + 1].clock - ev[i].clock, length[i]);
    if (i) EXPECT_EQ(ev[i].pass, ev[i - 1].pass + 1);
  }
  EXPECT_EQ(ev[3].state, LiveStamp::kStopped);
}

// "Áudio" left out of what is recorded: the armed input stays monitored, no file.
TEST_F(MidiInTest, ARecordPassCanLeaveTheAudioOut) {
  auto cap = std::make_unique<musian::FakeCaptureBackend>(kRate, 1, 0);
  eng.setCaptureBackend(std::move(cap));
  const std::string id = "fake-1";
  ASSERT_EQ(eng.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(eng.insertArm(1, true), 0);
  start();
  eng.recordSet(true, false);
  EXPECT_EQ(eng.recordSetNotes(true), 0);
  EXPECT_EQ(eng.recordSetAudio(false), 0);
  eng.play();
  for (int i = 0; i < 5; ++i) block(480);
  EXPECT_EQ(eng.recordState(), 2);
  eng.stop();
  block(480);
  for (int i = 0; i < 500 && eng.recordState() != 3; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(2));
  EXPECT_EQ(eng.recordState(), 3);
  EXPECT_EQ(eng.recordTakes(), "");
}

// Reading the devices may take long: it never holds the caller nor the events.
TEST_F(MidiInTest, RescanRunsOnItsOwn) {
  keys(Instrument::kSynth);
  start();
  EXPECT_EQ(eng.midiInListed(), 0);
  static std::atomic<bool> go, inside;  // outlive the last scan
  go = inside = false;
  midi->onDevices = [] {
    inside = true;
    while (!go) std::this_thread::sleep_for(std::chrono::milliseconds(1));
  };
  const int before = eng.midiInRescan();
  while (!inside) std::this_thread::yield();
  EXPECT_EQ(eng.midiInRescan(), before);  // one at a time
  midi->send("keys", 0x90, 60, 100, now());
  block(480);
  block(480);
  EXPECT_EQ(poll(LiveStamp::kNoteOn).size(), 1u);
  EXPECT_EQ(eng.midiInState(handle), 1);
  midi->unplug("keys");
  go = true;
  const auto done = [&] {
    for (int i = 0; i < 2000 && eng.midiInScans() == before; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    return eng.midiInScans();
  };
  EXPECT_EQ(done(), before + 1);
  EXPECT_EQ(eng.midiInListed(), 1);
  EXPECT_EQ(eng.midiInState(handle), 0);
  quiet();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  go = false;
  eng.midiInRescan();  // the engine may go away during one
  go = true;
}

// Played just before the first beat was heard: counted back from it.
TEST_F(MidiInTest, EarlyFirstNote) {
  keys();
  start();
  for (int i = 0; i < 10; ++i) block(480);
  eng.play();
  block(480);
  midi->send("keys", 0x90, 60, 100, at(static_cast<double>(played) - 40));
  block(480);
  const auto ev = poll(LiveStamp::kNoteOn);
  ASSERT_EQ(ev.size(), 1u);
  EXPECT_EQ(ev[0].state, LiveStamp::kLeadIn);
  EXPECT_EQ(ev[0].frame, 440 - kLatency);
}

TEST_F(MidiInTest, ListAndOpenErrors) {
  EXPECT_EQ(eng.midiInCount(), 2);
  musian::MidiInInfo d;
  int h = -1;
  ASSERT_EQ(eng.midiInInfo(1, &d, &h), 0);
  EXPECT_EQ(d.id, "pads");
  EXPECT_EQ(d.name, "Fake Pads");
  EXPECT_EQ(h, 0);
  const int open = eng.midiInOpen("pads");
  ASSERT_EQ(eng.midiInInfo(1, &d, &h), 0);
  EXPECT_EQ(h, open);
  EXPECT_EQ(eng.midiInInfo(2, &d, &h), -1);
  EXPECT_EQ(eng.midiInOpen("nothing"), musian::MidiInBackend::kMissing);
  midi->busy = true;
  EXPECT_EQ(eng.midiInOpen("keys"), musian::MidiInBackend::kBusy);
  midi->busy = false;
  EXPECT_EQ(eng.midiInClose(0), -1);
  EXPECT_EQ(eng.midiInClose(999), -1);
  midi->list.clear();
  for (int i = 0; i < 9; ++i) midi->list.push_back({"d" + std::to_string(i), "D", {}});
  for (int i = 0; i < 7; ++i) EXPECT_GT(eng.midiInOpen("d" + std::to_string(i)), 0);
  EXPECT_EQ(eng.midiInOpen("d7"), -5);
}

// Two MIDI threads, the app and the renderer at once: every on has its off.
TEST_F(MidiInTest, ThreadsNeverLeaveANoteOn) {
  const int ch = keys(Instrument::kSynth);
  ASSERT_GT(eng.midiInOpen("pads"), 0);
  start();
  std::atomic<bool> stop{false};
  std::atomic<int64_t> frame{0};
  eng.setLiveClockForTest([&] { return at(static_cast<double>(frame.load())); });
  std::vector<std::thread> players;
  for (const char* id : {"keys", "pads"})
    players.emplace_back([&, id] {
      for (int i = 0; i < 60000; ++i) {
        const int64_t t = at(static_cast<double>(frame.load()));
        midi->send(id, 0x90, 40 + i % 24, 90, t);
        midi->send(id, 0xB0, 64, i % 97 == 0 ? 127 : 0, t);
        midi->send(id, 0xB0, 7, i % 128, t);
        midi->send(id, 0x80, 40 + (i * 7) % 24, 0, t);
        if (i % 64 == 0) std::this_thread::yield();
      }
      for (int k = 40; k < 64; ++k) midi->send(id, 0x80, k, 0, 0);
      midi->send(id, 0xB0, 64, 0, 0);
    });
  std::thread audio([&] {
    std::vector<float> b(960);
    while (!stop.load()) {
      sink(b.data(), 480);
      frame += 480;
    }
  });
  int64_t ons = 0, offs = 0;
  bool lost = false;
  const auto drain = [&] {
    for (const auto& e : poll()) {
      ons += e.type == LiveStamp::kNoteOn;
      offs += e.type == LiveStamp::kNoteOff;
      lost = lost || e.type == LiveStamp::kLost;
    }
  };
  for (int i = 0; i < 300; ++i) {
    eng.liveNoteOn(ch, 80, 0.5f);
    eng.liveNoteOff(ch, 80);
    drain();
  }
  for (auto& t : players) t.join();
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  stop = true;
  audio.join();
  played = frame;
  drain();
  quiet();  // room again: a loss is reported
  drain();
  EXPECT_EQ(eng.liveHeldForTest(), 0);
  EXPECT_GT(ons, 0);
  if (!lost) EXPECT_EQ(ons, offs);
}
