#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <functional>
#include <memory>
#include <random>
#include <sstream>
#include <thread>
#include <vector>

#include "core/mixer.h"
#include "engine.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "synth/synth_params.h"
#include "test_dir.h"
#include "wav_test_util.h"

// Mixer extras (plan 23): 64 inserts, idle skipping, track delay, EQ width,
// pre-fader sends, send automation.
namespace fs = std::filesystem;
using musian::Engine;
using musian::ExportJob;
using musian::Mixer;

namespace {
constexpr int kRate = 48000;
constexpr int kFade = kRate / 100;
constexpr double kPi = 3.14159265358979323846;
constexpr int kDelayFx = 2, kReverb = 3, kComp = 4, kChorus = 11;
constexpr float kClick = 0.01f;  // -40 dBFS

float sine(double hz, double amp, int64_t f) { return static_cast<float>(amp * std::sin(2 * kPi * hz * static_cast<double>(f) / kRate)); }

// Drives a Mixer block by block; the source writes inserts' buses.
struct Rig {
  std::unique_ptr<Mixer> m = std::make_unique<Mixer>(kRate);
  int64_t pos = 0;
  std::vector<float> out = std::vector<float>(Mixer::kMaxBlock * 2);
  using Src = std::function<void(Mixer&, int64_t pos, int n)>;
  std::vector<float> run(int64_t frames, int block, const Src& src) {
    std::vector<float> all;
    for (int64_t done = 0; done < frames;) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - done));
      m->clear(n);
      if (src) src(*m, pos, n);
      m->process(n, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
      all.insert(all.end(), out.begin(), out.begin() + n * 2);
      pos += n;
      done += n;
    }
    return all;
  }
};
void add(Mixer& m, int i, int f, float v) {
  m.busL(i)[f] += v;
  m.busR(i)[f] += v;
}
Rig::Src feed(int i, std::function<float(int64_t)> g) {
  return [i, g](Mixer& m, int64_t pos, int n) {
    for (int f = 0; f < n; ++f) add(m, i, f, g(pos + f));
  };
}
Rig::Src dcOn(int i, float v) {
  return feed(i, [v](int64_t) { return v; });
}
// What is left of a sine of that frequency after the filter that cancels it:
// a click shows up at its own height, a smooth gain change hardly at all.
float clickOf(const std::vector<float>& x, double hz) {
  const double c = 2 * std::cos(2 * kPi * hz / kRate);
  double worst = 0;
  for (size_t f = 2; f < x.size() / 2; ++f)
    worst = std::max(worst, std::fabs(double(x[f * 2]) - c * x[(f - 1) * 2] + x[(f - 2) * 2]));
  return static_cast<float>(worst);
}
float peakIn(const std::vector<float>& x, size_t from, size_t to, int side = 0) {
  float p = 0;
  for (size_t f = from; f < to; ++f) p = std::max(p, std::fabs(x[f * 2 + static_cast<size_t>(side)]));
  return p;
}
void expectSame(const std::vector<float>& a, const std::vector<float>& b) {
  ASSERT_EQ(a.size(), b.size());
  for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << "sample " << i;
}

fs::path tmpDir(const std::string& name) {
  fs::path d = processTempDir() / "mixer_extras" / name;
  fs::remove_all(d);
  fs::create_directories(d);
  return d;
}
std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
int waitDone(Engine& e) {
  const auto t0 = std::chrono::steady_clock::now();
  while (e.exportState() == ExportJob::kRunning) {
    if (std::chrono::steady_clock::now() - t0 > std::chrono::seconds(60)) return -1;
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
  return e.exportState();
}
int sineChannel(Engine& e, int insert, int start, int length, int pitch = 69) {
  const int ch = e.addSynthChannel();
  e.synthParam(ch, musian::synth::kOsc1Wave, musian::synth::normChoice(musian::synth::kWaveSine, musian::synth::kWaveCount));
  const int32_t s = start, l = length;
  const uint8_t p = static_cast<uint8_t>(pitch);
  const float v = 0.8f;
  e.setChannelNotesIn(1, ch, &s, &l, &p, &v, nullptr, 1);
  EXPECT_EQ(e.routeChannel(ch, insert), 0);
  return ch;
}
int dcChannel(Engine& e, const fs::path& dir, int insert, float v, int frames) {
  const fs::path p = dir / ("dc" + std::to_string(insert) + ".wav");
  musian::WavWriter w;
  EXPECT_TRUE(w.open(p, kRate, 1, musian::WavWriter::kFloat32));
  std::vector<float> x(static_cast<size_t>(frames), v);
  EXPECT_TRUE(w.write(x.data(), x.data(), frames));
  EXPECT_TRUE(w.finish());
  const int ch = e.addChannel(u8(p));
  EXPECT_GT(ch, 0);
  EXPECT_EQ(e.setStep(ch, 0, true), 0);
  EXPECT_EQ(e.routeChannel(ch, insert), 0);
  return ch;
}
std::vector<float> playNew(Engine& e, int frames, int block = 509) {
  std::vector<float> out(static_cast<size_t>(frames) * 2);
  for (int f = 0; f < frames; f += block) e.renderOffline(out.data() + f * 2, std::min(block, frames - f));
  return out;
}
wavtest::Wav exported(Engine& e, const fs::path& p, int range, int tail) {
  EXPECT_EQ(e.exportStart(u8(p), 2, 2, range, tail, false), 0);
  EXPECT_EQ(waitDone(e), ExportJob::kDone);
  return wavtest::read(p);
}
void sendAutomation(Engine& e, int src, int dst, std::vector<float> t, std::vector<float> v, std::vector<int> types,
                    int64_t length) {
  const int id = e.automationCreate({musian::kAutoSendLevel, src, dst, 0});
  ASSERT_GT(id, 0);
  ASSERT_EQ(e.automationSetPoints(id, t.data(), v.data(), nullptr, types.data(), static_cast<int>(t.size())), 0);
  ASSERT_GT(e.addAutomationClip(e.addTrack(), id, 0, length, 0), 0);
}
}  // namespace

// ---- Inserts -----------------------------------------------------------

TEST(MixerExtras, SixtyFourInsertsBesideMaster) {
  EXPECT_EQ(musian_insert_count(), 65);
  EXPECT_EQ(Mixer::kInserts, 65);
  EXPECT_EQ(ExportJob::kInserts, 64);
  EXPECT_EQ(musian::InputBus::kInserts, 65);
  MusianEngine* e = musian_create(kRate);
  EXPECT_EQ(musian_set_insert_volume(e, 64, 1.f), 0);
  EXPECT_EQ(musian_set_insert_volume(e, 65, 1.f), -1);
  EXPECT_EQ(musian_mixer_send(e, 64, 63, 1.f, 0), 0);
  EXPECT_EQ(musian_mixer_send(e, 63, 64, 1.f, 0), -1);  // cycle
  EXPECT_EQ(musian_mixer_to_master(e, 64, 0), 0);
  EXPECT_EQ(musian_fx_set(e, 64, 9, 1), 0);
  EXPECT_EQ(musian_export_set_insert_name(e, 64, "Last"), 0);
  EXPECT_EQ(musian_insert_arm(e, 64, 1), 0);
  EXPECT_EQ(musian_insert_arm(e, 65, 1), -1);
  EXPECT_GT(musian_automation_create(e, 3, 64, 0, 0), 0);
  musian_destroy(e);
}

TEST(MixerExtras, LastInsertIsHeardAndMetered) {
  Rig r;
  const auto y = r.run(4800, 480, dcOn(Mixer::kInserts - 1, 0.5f));
  EXPECT_FLOAT_EQ(y[9000], 0.5f);
  std::vector<float> pk(static_cast<size_t>(Mixer::kInserts) * 2);
  ASSERT_EQ(r.m->peaks(pk.data()), 0);
  EXPECT_FLOAT_EQ(pk[static_cast<size_t>(Mixer::kInserts - 1) * 2], 0.5f);
}

TEST(MixerExtras, SplitExportWritesTheLastInsertWithItsLeadingSilence) {
  const fs::path d = tmpDir("split");
  Engine e(kRate, nullptr);
  sineChannel(e, 1, 0, 48);
  sineChannel(e, Mixer::kInserts - 1, 192, 48, 76);  // starts at beat 2
  ASSERT_EQ(e.setInsertName(Mixer::kInserts - 1, "Last"), 0);
  ASSERT_EQ(e.exportStart(u8(d / "x.wav"), 2, 2, 1, 0, true), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  const auto ma = wavtest::read(d / "x_Master.wav"), a = wavtest::read(d / "x_Insert 1.wav"),
             b = wavtest::read(d / "x_Last.wav");
  ASSERT_TRUE(ma.ok && a.ok && b.ok);
  ASSERT_EQ(ma.frames(), a.frames());
  ASSERT_EQ(ma.frames(), b.frames());
  EXPECT_EQ(peakIn(b.floats, 0, 47000), 0.f);
  EXPECT_GT(peakIn(b.floats, 48000, 60000), 0.05f);
  for (size_t k = 0; k < ma.floats.size(); ++k) ASSERT_NEAR(ma.floats[k], a.floats[k] + b.floats[k], 1e-6f) << k;
  int files = 0;
  for (const auto& x : fs::directory_iterator(d)) files += x.is_regular_file();
  EXPECT_EQ(files, 3);
}

// A project load sends everything before anything renders.
TEST(MixerExtras, WholeProjectLoadsWithoutARenderInBetween) {
  Rig r;
  Mixer& m = *r.m;
  for (int i = 0; i < Mixer::kInserts; ++i) {
    for (int b = 0; b < Mixer::kBands; ++b) {
      ASSERT_EQ(m.setEq(i, b, 1000.f, 0.f), 0);
      ASSERT_EQ(m.setEqQ(i, b, 1.f), 0);
    }
    for (int s = 0; s < Mixer::kSlots; ++s) {
      ASSERT_EQ(m.setFx(i, s, 16), 0) << i << " " << s;
      ASSERT_EQ(m.setFxMix(i, s, 1.f), 0);
      ASSERT_EQ(m.setFxEnabled(i, s, false), 0);
    }
    ASSERT_EQ(m.setSlotsEnabled(i, true), 0);
  }
  ASSERT_EQ(m.setEq(Mixer::kInserts - 1, 0, 200.f, 18.f), 0);
  ASSERT_EQ(m.setEq(0, 1, 1000.f, 0.f), 0);
  const auto y = r.run(48000, 480, dcOn(Mixer::kInserts - 1, 0.1f));
  EXPECT_NEAR(y[95000], 0.1 * std::pow(10.0, 18.0 / 20), 0.01);
}

// ---- Idle inserts ------------------------------------------------------

namespace {
// Everything at once, with silence between the bursts; edits at fixed frames.
std::vector<float> busySession(bool skip, int block, int64_t* skipped = nullptr) {
  Rig r;
  Mixer& m = *r.m;
  m.setIdleSkipForTest(skip);
  m.setEq(1, 0, 60.f, 12.f);
  m.setEq(1, 1, 500.f, -9.f);
  m.setEqQ(1, 1, 4.f);
  m.setDelay(1, 123.4f);
  m.setSend(1, 2, 0.7f, false);
  m.setSendPre(1, 2, true);
  m.setSend(3, 4, 0.f, true);
  m.setSendPre(3, 4, true);
  m.setFx(2, 0, kReverb);
  m.setFx(4, 0, kComp);
  m.setFxParam(4, 0, 0, 0.5f);
  m.setFxParam(4, 0, 5, 1.f);
  m.setFx(5, 0, kChorus);
  m.setFx(6, 0, kDelayFx);
  m.setFxEnabled(6, 0, false);
  m.setSend(6, 1, 0.5f, false);
  m.setStereoSep(3, 0.5f);
  m.setDelay(3, 10.f);
  std::vector<float> all;
  const std::vector<std::function<void()>> edits = {
      [&] { m.setVolume(1, 0.3f); },
      [&] { m.setDelay(1, 31.f); m.setDelay(6, 200.f); },
      [&] { m.setSolo(5, true); m.setSwap(3, true); },
      [&] { m.setSolo(5, false); m.setPan(6, -0.5f); m.setSendPre(6, 1, true); },
      [&] { m.setSend(6, 1, -1.f, false); m.setFxEnabled(6, 0, true); },
      [&] { m.setMute(1, true); m.setDelay(3, 0.f); },
      [&] { m.setMute(1, false); m.setPhaseInvert(1, true); m.setSend(3, 4, 0.4f, false); },
  };
  for (const auto& edit : edits) {
    edit();
    const auto y = r.run(24000, block, [](Mixer& mx, int64_t pos, int n) {
      for (int f = 0; f < n; ++f) {
        const int64_t t = pos + f;
        if (t % 24000 < 5000) add(mx, 1, f, sine(110, 0.5, t));
        if (t % 48000 < 700) add(mx, 3, f, sine(900, 0.5, t));
        if (t % 48000 > 30000) add(mx, 4, f, sine(300, 0.3, t));
        if (t < 3000) add(mx, 5, f, sine(700, 0.3, t));
        if (t % 72000 > 71000) add(mx, 6, f, sine(210, 0.4, t));
      }
    });
    all.insert(all.end(), y.begin(), y.end());
  }
  if (skipped) *skipped = m.idleSkippedForTest();
  return all;
}
}  // namespace

TEST(MixerExtras, IdleInsertsAreSkippedWithoutAnyDifference) {
  int64_t with = 0, without = 0;
  const auto a = busySession(true, 240, &with);
  const auto b = busySession(false, 240, &without);
  EXPECT_GT(peakIn(a, 0, a.size() / 2), 0.1f);
  expectSame(a, b);
  EXPECT_EQ(without, 0);
  EXPECT_GT(with, 700 * (Mixer::kInserts - 7));  // 700 blocks: every unused insert, and some used ones
}

TEST(MixerExtras, ResultDoesNotDependOnTheBlockSize) {
  const auto a = busySession(true, 240);
  for (const int block : {1000, 37}) expectSame(a, busySession(true, block));
}

// Review focus 1. The numbers of an optimised build are in the task report;
// here only that idle inserts are a small part of the work.
TEST(MixerExtrasPerf, IdleInsertsCostLittle) {
  const auto time = [](bool skip) {
    Rig r;
    r.m->setIdleSkipForTest(skip);
    for (int i = 1; i <= 3; ++i)
      for (int s = 0; s < Mixer::kSlots; ++s) r.m->setFx(i, s, 1 + (i * 5 + s) % 16);
    const auto src = [](Mixer& m, int64_t pos, int n) {
      for (int i = 1; i <= 3; ++i)
        for (int f = 0; f < n; ++f) add(m, i, f, sine(100.0 * i, 0.3, pos + f));
    };
    r.run(4800, 480, src);
    const auto t0 = std::chrono::steady_clock::now();
    r.run(48000, 480, src);
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 100;
  };
  const double on = time(true), off = time(false);
  std::printf("[ bench ] 64 inserts, 3 busy, 480 frames: %.3f ms/block (without skipping %.3f)\n", on, off);
  EXPECT_LT(on, 10.0);  // loose (unoptimised Debug)
}

// ---- Track delay -------------------------------------------------------

TEST(MixerExtras, DelayArgs) {
  Rig r;
  EXPECT_EQ(r.m->setDelay(1, 0.f), 0);
  EXPECT_EQ(r.m->setDelay(1, 500.f), 0);
  EXPECT_EQ(r.m->setDelay(0, 10.f), 0);
  EXPECT_EQ(r.m->setDelay(1, 500.1f), -1);
  EXPECT_EQ(r.m->setDelay(1, -1.f), -1);
  EXPECT_EQ(r.m->setDelay(1, NAN), -1);
  EXPECT_EQ(r.m->setDelay(Mixer::kInserts, 1.f), -1);
  EXPECT_EQ(musian_set_insert_delay(nullptr, 1, 1.f), -1);
}

TEST(MixerExtras, DelayIsExactForMasterAndSends) {
  for (const float ms : {1.f, 10.01f, 500.f}) {
    Rig r;
    const int d = static_cast<int>(std::lround(ms * kRate / 1000.0));
    ASSERT_EQ(r.m->setDelay(1, ms), 0);
    ASSERT_EQ(r.m->setSend(1, 2, 0.5f, false), 0);
    ASSERT_EQ(r.m->setSend(1, 3, 0.25f, false), 0);
    ASSERT_EQ(r.m->setSendPre(1, 3, true), 0);
    ASSERT_EQ(r.m->setVolume(1, 0.5f), 0);
    r.run(4800, 480, nullptr);
    const int64_t t0 = r.pos;
    const auto y = r.run(30000, 480, feed(1, [t0](int64_t t) { return t == t0 + 100 ? 1.f : 0.f; }));
    for (int f = 0; f < 30000; ++f)
      ASSERT_FLOAT_EQ(y[static_cast<size_t>(f) * 2], f == 100 + d ? 0.5f + 0.25f + 0.25f : 0.f) << ms << " " << f;
  }
}

TEST(MixerExtras, DelayedInsertStartsLikeAnUndelayedOne) {
  Rig a, b;
  ASSERT_EQ(b.m->setDelay(1, 20.f), 0);
  const auto x = a.run(9600, 480, dcOn(1, 0.5f)), y = b.run(9600, 480, dcOn(1, 0.5f));
  for (size_t f = 0; f < 9600; ++f) ASSERT_EQ(y[f * 2], f < 960 ? 0.f : x[(f - 960) * 2]) << f;
}

// Review focus 2.
TEST(MixerExtras, ChangingTheDelayWhilePlayingDoesNotClick) {
  Rig r;
  const auto src = feed(1, [](int64_t t) { return sine(200, 0.9, t); });
  std::vector<float> all = r.run(4900, 128, src);
  const auto go = [&](float ms, int frames) {
    ASSERT_EQ(r.m->setDelay(1, ms), 0);
    const auto y = r.run(frames, 128, src);
    all.insert(all.end(), y.begin(), y.end());
  };
  go(100.f, 9000);  // the first one also starts an empty line
  go(37.3f, 9000);
  go(0.f, 9000);
  go(500.f, 40000);
  for (int k = 0; k < 60; ++k) go(static_cast<float>((k * 37) % 500), 128);  // a drag
  go(0.f, 9000);
  EXPECT_LT(clickOf(std::vector<float>(all.begin() + 200, all.end()), 200), kClick);
  EXPECT_NEAR(peakIn(all, all.size() / 2 - 4800, all.size() / 2), 0.9f, 0.01f);
  // The change is over after 10 ms.
  const int64_t t0 = r.pos;
  ASSERT_EQ(r.m->setDelay(1, 50.f), 0);
  const auto y = r.run(4800, 128, src);
  for (int f = kFade; f < 4800; ++f)
    ASSERT_FLOAT_EQ(y[static_cast<size_t>(f) * 2], sine(200, 0.9, t0 + f - 2400)) << f;
}

TEST(MixerExtras, MuteActsAtOnceOnADelayedInsert) {
  Rig r;
  ASSERT_EQ(r.m->setDelay(1, 400.f), 0);
  r.run(48000, 480, dcOn(1, 0.5f));
  ASSERT_EQ(r.m->setMute(1, true), 0);
  const auto y = r.run(4800, 480, dcOn(1, 0.5f));
  EXPECT_EQ(peakIn(y, kFade, 4800), 0.f);
}

// The last sound sits in a chain of delays, silent for longer than the 200 ms
// after which a tail normally ends.
TEST(MixerExtras, ExportWaitsForDelayedSoundAndEqualsRealtime) {
  const fs::path d = tmpDir("tail");
  const auto build = [&](Engine& e) {
    dcChannel(e, d, 1, 0.5f, 2000);
    ASSERT_EQ(e.setInsertDelay(1, 500.f), 0);
    ASSERT_EQ(e.setInsertDelay(2, 450.f), 0);
    ASSERT_EQ(e.setInsertDelay(3, 499.f), 0);
    ASSERT_EQ(e.setInsertDelay(0, 300.f), 0);
    ASSERT_EQ(e.mixerSend(1, 2, 1.f, false), 0);
    ASSERT_EQ(e.mixerSend(2, 3, 1.f, false), 0);
    ASSERT_EQ(e.mixerSendPre(2, 3, true), 0);
    ASSERT_EQ(e.setInsertVolume(2, 0.f), 0);  // only its pre-fader send sounds
    ASSERT_EQ(e.mixerToMaster(1, false), 0);
    ASSERT_EQ(e.mixerToMaster(2, false), 0);
    ASSERT_GT(e.addPatternClip(e.addTrack(), 1, 0, 1500, 0), 0);
    e.setSongMode(true);
  };
  const auto pa = std::make_unique<Engine>(kRate, nullptr);  // several on the stack are too many
  Engine& a = *pa;
  build(a);
  // Played before, with other delays and a full line.
  a.play();
  playNew(a, 30000);
  ASSERT_EQ(a.setInsertDelay(1, 20.f), 0);
  playNew(a, 200);
  ASSERT_EQ(a.setInsertDelay(1, 500.f), 0);
  playNew(a, 100);  // mid crossfade
  const auto w = exported(a, d / "a.wav", 0, 0);
  ASSERT_TRUE(w.ok);
  const size_t at = 24000 + 21600 + 23952 + 14400;
  ASSERT_GT(w.frames(), at + 1500);
  EXPECT_EQ(peakIn(w.floats, 0, at), 0.f);
  EXPECT_GT(peakIn(w.floats, at, w.frames()), 0.2f);
  EXPECT_LT(w.frames(), at + 1500 + 9600 + 9600);  // and stops 200 ms later

  // Range only: identical to a clean real-time render, whatever played before.
  const auto pc = std::make_unique<Engine>(kRate, nullptr), pc2 = std::make_unique<Engine>(kRate, nullptr);
  Engine &c = *pc, &c2 = *pc2;
  for (Engine* e : {&c, &c2}) {
    sineChannel(*e, 1, 0, 300);
    ASSERT_EQ(e->setInsertDelay(1, 77.f), 0);
    ASSERT_EQ(e->mixerSend(1, 2, 0.8f, false), 0);
    ASSERT_EQ(e->mixerSendPre(1, 2, true), 0);
    ASSERT_EQ(e->setInsertDelay(2, 5.f), 0);
  }
  c.play();
  playNew(c, 5000);
  ASSERT_EQ(c.setInsertDelay(1, 300.f), 0);
  playNew(c, 100);
  ASSERT_EQ(c.setInsertDelay(1, 77.f), 0);
  c.stop();
  const auto wc = exported(c, d / "c.wav", 1, 1);
  c2.play();
  expectSame(wc.floats, playNew(c2, 96000));
}

// ---- EQ width ----------------------------------------------------------

namespace {
float gainAt(int band, float freq, float gainDb, float q, double hz) {  // q < 0: never set
  Rig r;
  EXPECT_EQ(r.m->setEq(1, band, freq, gainDb), 0);
  if (q > 0) EXPECT_EQ(r.m->setEqQ(1, band, q), 0);
  const auto y = r.run(48000, 480, feed(1, [hz](int64_t t) { return sine(hz, 0.05, t); }));
  return 20.f * std::log10(peakIn(y, 24000, 48000) / 0.05f);
}
}  // namespace

TEST(MixerExtras, EqQSetsTheWidthOfTheMiddleBand) {
  EXPECT_NEAR(gainAt(1, 1000, 12, 8.f, 1000), 12.f, 0.1f);
  EXPECT_NEAR(gainAt(1, 1000, 12, 0.3f, 1000), 12.f, 0.1f);
  EXPECT_LT(gainAt(1, 1000, 12, 8.f, 500), 0.5f);
  EXPECT_GT(gainAt(1, 1000, 12, 0.3f, 500), 9.f);
}

TEST(MixerExtras, EqOuterBandsStayShelves) {
  for (const float q : {0.3f, 0.70710678f, 8.f}) {
    EXPECT_NEAR(gainAt(0, 400, 12, q, 20), 12.f, 0.8f) << q;
    EXPECT_NEAR(gainAt(0, 400, 12, q, 18000), 0.f, 0.3f) << q;
    EXPECT_NEAR(gainAt(2, 4000, -12, q, 20), 0.f, 0.3f) << q;
    EXPECT_NEAR(gainAt(2, 4000, -12, q, 20000), -12.f, 0.8f) << q;
  }
  EXPECT_GT(gainAt(0, 400, 12, 4.f, 900), gainAt(0, 400, 12, 0.5f, 900) + 3.f);
}

TEST(MixerExtras, EqDefaultQChangesNothing) {
  const auto run = [](int mode) {  // 0 never set, 1 defaults, 2 moved away and back, 3 four decimals
    Rig r;
    std::mt19937 rng(5);
    std::uniform_real_distribution<float> u(-0.3f, 0.3f);
    for (int b = 0; b < 3; ++b) {
      if (mode == 2) EXPECT_EQ(r.m->setEqQ(1, b, 5.f), 0);
      EXPECT_EQ(r.m->setEq(1, b, 200.f * static_cast<float>(1 + 9 * b), 7.f), 0);
      const float q = Mixer::eqDefaultQ(b);
      if (mode) EXPECT_EQ(r.m->setEqQ(1, b, mode == 3 ? std::round(q * 1e4f) / 1e4f : q), 0);
    }
    return r.run(20000, 480, [&](Mixer& m, int64_t, int n) {
      for (int f = 0; f < n; ++f) add(m, 1, f, u(rng));
    });
  };
  const auto a = run(0);
  for (const int mode : {1, 2, 3}) expectSame(a, run(mode));
  EXPECT_FLOAT_EQ(Mixer::eqDefaultQ(1), 0.7f);
  EXPECT_FLOAT_EQ(Mixer::eqDefaultQ(0), 0.70710678f);
}

TEST(MixerExtras, EqQArgs) {
  Rig r;
  EXPECT_EQ(r.m->setEqQ(1, 0, 0.3f), 0);
  EXPECT_EQ(r.m->setEqQ(1, 2, 8.f), 0);
  EXPECT_EQ(r.m->setEqQ(1, 0, 0.29f), -1);
  EXPECT_EQ(r.m->setEqQ(1, 0, 8.1f), -1);
  EXPECT_EQ(r.m->setEqQ(1, 0, NAN), -1);
  EXPECT_EQ(r.m->setEqQ(1, 3, 1.f), -1);
  EXPECT_EQ(r.m->setEqQ(Mixer::kInserts, 0, 1.f), -1);
  EXPECT_EQ(musian_set_eq_q(nullptr, 1, 0, 1.f), -1);
}

// ---- Pre-fader sends ---------------------------------------------------

TEST(MixerExtras, SendPreNeedsALink) {
  Rig r;
  EXPECT_EQ(r.m->setSendPre(1, 2, true), -1);
  EXPECT_EQ(r.m->setSendPre(1, 1, true), -1);
  EXPECT_EQ(r.m->setSendPre(0, 1, true), -1);
  EXPECT_EQ(r.m->setSendPre(1, Mixer::kInserts, true), -1);
  ASSERT_EQ(r.m->setSend(1, 2, 0.5f, false), 0);
  EXPECT_EQ(r.m->setSendPre(1, 2, true), 0);
  // A removed link forgets it.
  ASSERT_EQ(r.m->setSend(1, 2, -1.f, false), 0);
  EXPECT_EQ(r.m->setSendPre(1, 2, true), -1);
  ASSERT_EQ(r.m->setSend(1, 2, 0.5f, false), 0);
  ASSERT_EQ(r.m->setVolume(1, 0.f), 0);
  EXPECT_EQ(r.run(4800, 480, dcOn(1, 0.5f))[9000], 0.f);
}

TEST(MixerExtras, PreFaderSendIgnoresFaderAndPanButNotMuteOrSolo) {
  Rig r;
  Mixer& m = *r.m;
  ASSERT_EQ(m.setToMaster(1, false), 0);
  ASSERT_EQ(m.setSend(1, 2, 0.5f, false), 0);
  ASSERT_EQ(m.setSendPre(1, 2, true), 0);
  const auto level = [&](int side) { return r.run(4800, 480, dcOn(1, 0.4f))[static_cast<size_t>(9000 + side)]; };
  EXPECT_FLOAT_EQ(level(0), 0.2f);
  m.setVolume(1, 0.f);
  m.setPan(1, 1.f);
  EXPECT_FLOAT_EQ(level(0), 0.2f);
  EXPECT_FLOAT_EQ(level(1), 0.2f);
  EXPECT_TRUE(m.audibleInserts()[1]);
  m.setSend(1, 2, 0.25f, false);  // a new level keeps it pre-fader
  EXPECT_FLOAT_EQ(level(0), 0.1f);
  m.setMute(1, true);
  EXPECT_EQ(level(0), 0.f);
  EXPECT_FALSE(m.audibleInserts()[1]);
  m.setMute(1, false);
  m.setSolo(5, true);
  EXPECT_EQ(level(0), 0.f);
  m.setSolo(5, false);
  EXPECT_FLOAT_EQ(level(0), 0.1f);
  m.setSendPre(1, 2, false);
  EXPECT_EQ(level(0), 0.f);
  EXPECT_FALSE(m.audibleInserts()[1]);
}

TEST(MixerExtras, SwitchingASendToPreFaderIsRamped) {
  Rig r;
  ASSERT_EQ(r.m->setSend(1, 2, 1.f, false), 0);
  ASSERT_EQ(r.m->setVolume(1, 0.1f), 0);
  const auto src = feed(1, [](int64_t t) { return sine(200, 0.5, t); });
  auto all = r.run(4900, 128, src);
  for (const bool pre : {true, false}) {
    ASSERT_EQ(r.m->setSendPre(1, 2, pre), 0);
    const auto y = r.run(4900, 128, src);
    EXPECT_NEAR(peakIn(y, 2000, 4900), pre ? 0.55f : 0.1f, 0.001f);
    all.insert(all.end(), y.begin(), y.end());
  }
  ASSERT_EQ(r.m->setSendPre(1, 2, true), 0);  // removed while pre: fades out as it was
  r.run(4900, 128, src);
  ASSERT_EQ(r.m->setSend(1, 2, -1.f, false), 0);
  const auto y = r.run(4900, 128, src);
  EXPECT_GT(peakIn(y, 60, 300), 0.35f);
  EXPECT_NEAR(peakIn(y, 2000, 4900), 0.05f, 0.001f);
  EXPECT_LT(clickOf(std::vector<float>(all.begin() + 1000, all.end()), 200), kClick);
}

// Review focus 3.
TEST(MixerExtras, PreFaderSidechainSourceMutedSoloedOrDown) {
  Rig r;
  Mixer& m = *r.m;
  ASSERT_EQ(m.setFx(2, 0, kComp), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 0, 0.5f), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 5, 1.f), 0);
  ASSERT_EQ(m.setSend(1, 2, 0.f, true), 0);
  const auto pk = [&] {  // the tone on 2, a kick on 1 that must never be heard
    const auto y = r.run(48000, 240, [](Mixer& mx, int64_t, int n) {
      for (int f = 0; f < n; ++f) {
        add(mx, 1, f, 0.9f);
        add(mx, 2, f, 0.25f);
      }
    });
    return peakIn(y, 36000, 48000);
  };
  ASSERT_EQ(m.setVolume(1, 0.f), 0);
  EXPECT_NEAR(pk(), 0.25f, 0.01f);  // post-fader: nothing to duck on
  ASSERT_EQ(m.setSendPre(1, 2, true), 0);
  EXPECT_LT(pk(), 0.1f);  // fader at 0
  ASSERT_EQ(m.setSolo(2, true), 0);
  ASSERT_EQ(m.setVolume(1, 1.f), 0);
  EXPECT_LT(pk(), 0.1f);  // soloed away: silent, still ducks
  ASSERT_EQ(m.setMute(1, true), 0);
  EXPECT_NEAR(pk(), 0.25f, 0.01f);  // muted: no
  ASSERT_EQ(m.setMute(1, false), 0);
  ASSERT_EQ(m.setSolo(2, false), 0);
  ASSERT_EQ(m.setSolo(1, true), 0);
  EXPECT_NEAR(pk(), 0.9f, 0.01f);  // soloed: only the kick
}

// ---- Send automation ---------------------------------------------------

TEST(MixerExtras, SendAutomationTargets) {
  Engine e(kRate, nullptr);
  EXPECT_EQ(int{musian::kAutoSendLevel}, 15);
  EXPECT_GT(e.automationCreate({15, 1, 2, 0}), 0);  // the link may come later
  EXPECT_EQ(e.automationCreate({15, 0, 2, 0}), -1);
  EXPECT_EQ(e.automationCreate({15, 1, 0, 0}), -1);
  EXPECT_EQ(e.automationCreate({15, 1, 1, 0}), -1);
  EXPECT_EQ(e.automationCreate({15, 1, Mixer::kInserts, 0}), -1);
}

TEST(MixerExtras, SendLevelFollowsAutomation) {
  const fs::path d = tmpDir("sendauto");
  const auto build = [&](Engine& e, bool link) {
    dcChannel(e, d, 1, 0.5f, 48000);
    ASSERT_EQ(e.mixerToMaster(1, false), 0);
    if (link) ASSERT_EQ(e.mixerSend(1, 2, 1.f, false), 0);
    ASSERT_GT(e.addPatternClip(e.addTrack(), 1, 0, 48000, 0), 0);
    sendAutomation(e, 1, 2, {0, 96, 144}, {0.f, 0.8f, 0.4f}, {0, musian::kCurveHold, musian::kCurveHold}, 48000);
    e.setSongMode(true);
    playNew(e, 960);  // stopped: the routing settles
  };
  const auto pa = std::make_unique<Engine>(kRate, nullptr);
  Engine& a = *pa;
  build(a, true);
  a.play();
  const auto y = playNew(a, 48000);
  const float full = y[2 * 30000];  // hold at 0.8 * 1.25 = 1
  EXPECT_GT(full, 0.1f);
  EXPECT_NEAR(y[2 * 12000], full * 0.5f, full * 0.01f);
  EXPECT_NEAR(y[2 * 40000], full * 0.5f, full * 0.001f);
  EXPECT_NEAR(y[0], 0.f, full * 0.01f);
  // Whatever the block size, whatever played before, and exported.
  const auto pb = std::make_unique<Engine>(kRate, nullptr);
  Engine& b = *pb;
  build(b, true);
  b.play();
  expectSame(y, playNew(b, 48000, 1024));
  a.stop();
  expectSame(y, exported(a, d / "a.wav", 0, 1).floats);
  // Without a link there is nothing to automate; adding it brings it to life.
  const auto pc = std::make_unique<Engine>(kRate, nullptr);
  Engine& c = *pc;
  build(c, false);
  c.play();
  EXPECT_EQ(peakIn(playNew(c, 24000), 0, 24000), 0.f);
  ASSERT_EQ(c.mixerSend(1, 2, 1.f, false), 0);
  EXPECT_NEAR(playNew(c, 20000)[2 * 19000], full * 0.5f, full * 0.001f);
}

TEST(MixerExtras, KnobAfterSendAutomationWins) {
  Rig r;
  Mixer& m = *r.m;
  ASSERT_EQ(m.setToMaster(1, false), 0);
  ASSERT_EQ(m.setSend(1, 2, 0.5f, false), 0);
  r.run(480, 480, dcOn(1, 1.f));
  m.automateSend(1, 2, 1.f, 240);
  EXPECT_FLOAT_EQ(r.run(2400, 480, dcOn(1, 1.f))[4000], 1.f);
  EXPECT_TRUE(m.audibleInserts()[1]);
  ASSERT_EQ(m.setSend(3, 4, 1.f, false), 0);  // another edit does not bring the knob back
  EXPECT_FLOAT_EQ(r.run(2400, 480, dcOn(1, 1.f))[4000], 1.f);
  ASSERT_EQ(m.setSend(1, 2, 0.25f, false), 0);
  EXPECT_FLOAT_EQ(r.run(2400, 480, dcOn(1, 1.f))[4000], 0.25f);
  m.automateSend(1, 2, 0.f, 1);
  r.run(2400, 480, dcOn(1, 1.f));
  EXPECT_FALSE(m.audibleInserts()[1]);
}
