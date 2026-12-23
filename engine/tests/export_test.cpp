#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <sstream>
#include <thread>
#include <vector>

#include "engine.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "synth/synth_params.h"
#include "test_dir.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::Engine;
using musian::ExportJob;

namespace {
constexpr int kRate = 48000;
constexpr int64_t kPatFrames = 96000;  // 16 steps at 120 BPM, 48 kHz

fs::path tmpDir(const std::string& name) {
  fs::path d = processTempDir() / "export" / name;
  fs::remove_all(d);
  fs::create_directories(d);
  return d;
}
std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
int waitDone(Engine& e, int timeoutMs = 60000) {
  const auto t0 = std::chrono::steady_clock::now();
  while (e.exportState() == ExportJob::kRunning) {
    if (std::chrono::steady_clock::now() - t0 > std::chrono::milliseconds(timeoutMs)) return -1;
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
  return e.exportState();
}
// Sine synth channel with one note (ticks: 96 per beat) in the given pattern.
int sineChannel(Engine& e, int pattern = 1, int start = 0, int length = 96, int pitch = 69) {
  const int ch = e.addSynthChannel();
  e.synthParam(ch, musian::synth::kOsc1Wave, musian::synth::normChoice(musian::synth::kWaveSine, musian::synth::kWaveCount));
  const int32_t s = start, l = length;
  const uint8_t p = static_cast<uint8_t>(pitch);
  const float v = 0.8f;
  e.setChannelNotesIn(pattern, ch, &s, &l, &p, &v, nullptr, 1);
  return ch;
}
std::vector<std::string> lines(const std::string& s) {
  std::vector<std::string> out;
  std::stringstream ss(s);
  std::string l;
  while (std::getline(ss, l)) out.push_back(l);
  return out;
}
fs::path fromU8(const std::string& s) { return fs::path(std::u8string(s.begin(), s.end())); }
float peak(const std::vector<float>& v) {
  float m = 0;
  for (float x : v) m = std::max(m, std::fabs(x));
  return m;
}
}  // namespace

TEST(Export, PatternEqualsRenderOffline) {
  const fs::path d = tmpDir("pattern");
  Engine a(kRate, nullptr);
  sineChannel(a);
  ASSERT_EQ(a.exportStart(u8(d / "p.wav"), 2, 2, 1, 1, false), 0);
  ASSERT_EQ(waitDone(a), ExportJob::kDone);
  const auto w = wavtest::read(d / "p.wav");
  ASSERT_TRUE(w.ok);
  ASSERT_EQ(w.frames(), static_cast<uint64_t>(kPatFrames));

  Engine b(kRate, nullptr);
  sineChannel(b);
  b.play();
  std::vector<float> ref(static_cast<size_t>(kPatFrames) * 2);
  b.renderOffline(ref.data(), static_cast<int>(kPatFrames));
  ASSERT_GT(peak(ref), 0.05f);
  ASSERT_EQ(w.floats.size(), ref.size());
  for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << i;
  EXPECT_EQ(a.exportFiles(), u8(d / "p.wav"));
  EXPECT_FLOAT_EQ(a.exportProgress(), 1.f);
}

TEST(Export, SongRangeEndsAtLastClipEnd) {
  const fs::path d = tmpDir("song");
  Engine e(kRate, nullptr);
  sineChannel(e);
  const int t = e.addTrack();
  ASSERT_GT(e.addPatternClip(t, 1, 1000, 5000, 0), 0);
  ASSERT_GT(e.addPatternClip(t, 1, 20000, 7000, 0), 0);
  ASSERT_EQ(e.exportStart(u8(d / "s.wav"), 2, 2, 0, 1, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  EXPECT_EQ(wavtest::read(d / "s.wav").frames(), 27000u);
}

TEST(Export, EmptySongIsAnError) {
  const fs::path d = tmpDir("empty");
  Engine e(kRate, nullptr);
  ASSERT_EQ(e.exportStart(u8(d / "s.wav"), 0, 2, 0, 1, false), 0);
  EXPECT_EQ(waitDone(e), ExportJob::kError);
  EXPECT_TRUE(fs::is_empty(d));
}

TEST(Export, TailCutIsExact) {
  const fs::path d = tmpDir("cut");
  Engine e(kRate, nullptr);
  sineChannel(e, 1, 0, 96 * 4);  // note to the very end
  e.fxSet(0, 0, 2);              // Delay on Master
  ASSERT_EQ(e.exportStart(u8(d / "c.wav"), 1, 2, 1, 1, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  EXPECT_EQ(wavtest::read(d / "c.wav").frames(), static_cast<uint64_t>(kPatFrames));
}

TEST(Export, TailLeaveStopsAfterDecayWithinTenSeconds) {
  const fs::path d = tmpDir("tail");
  Engine e(kRate, nullptr);
  sineChannel(e, 1, 96 * 3, 90);  // last beat
  e.fxSet(0, 0, 2);               // Delay on Master: echoes past the range end
  ASSERT_EQ(e.exportStart(u8(d / "t.wav"), 2, 2, 1, 0, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  const auto w = wavtest::read(d / "t.wav");
  const uint64_t n = w.frames();
  EXPECT_GT(n, static_cast<uint64_t>(kPatFrames + kRate / 5));
  EXPECT_LE(n, static_cast<uint64_t>(kPatFrames + 10 * kRate));
  // Something audible after the range end (the echoes), and the file ends on
  // 200 ms under -90 dBFS.
  float after = 0;
  for (uint64_t i = kPatFrames * 2; i < (n - kRate / 5) * 2; ++i) after = std::max(after, std::fabs(w.floats[i]));
  EXPECT_GT(after, 1e-3f);
  for (uint64_t i = (n - kRate / 5) * 2; i < n * 2; ++i) ASSERT_LT(std::fabs(w.floats[i]), 3.17e-5f) << i;
}

TEST(Export, TailLeaveWithoutTailStopsAfter200ms) {
  const fs::path d = tmpDir("notail");
  Engine e(kRate, nullptr);  // empty pattern: silent
  ASSERT_EQ(e.exportStart(u8(d / "q.wav"), 2, 2, 1, 0, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  EXPECT_EQ(wavtest::read(d / "q.wav").frames(), static_cast<uint64_t>(kPatFrames + kRate / 5));
}

TEST(Export, MetronomeIsNeverRendered) {
  const fs::path d = tmpDir("click");
  Engine e(kRate, nullptr);
  e.setMetronome(true);
  ASSERT_EQ(e.exportStart(u8(d / "m.wav"), 2, 2, 1, 1, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  EXPECT_EQ(peak(wavtest::read(d / "m.wav").floats), 0.f);
}

TEST(Export, SplitWritesMasterAndAudibleInsertsThatSumToMaster) {
  const fs::path d = tmpDir("split");
  Engine e(kRate, nullptr);
  const int a = sineChannel(e, 1, 0, 96, 69);
  const int b = sineChannel(e, 1, 96, 96, 76);
  ASSERT_EQ(e.routeChannel(a, 1), 0);
  ASSERT_EQ(e.routeChannel(b, 2), 0);
  ASSERT_EQ(e.setInsertName(1, "Bass/Lead"), 0);
  ASSERT_EQ(e.exportStart(u8(d / "mix.wav"), 2, 2, 1, 0, true), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  const auto files = lines(e.exportFiles());
  ASSERT_EQ(files.size(), 3u);
  EXPECT_EQ(files[0], u8(d / "mix_Master.wav"));
  EXPECT_EQ(files[1], u8(d / "mix_Bass_Lead.wav"));
  EXPECT_EQ(files[2], u8(d / "mix_Insert 2.wav"));
  std::vector<fs::path> onDisk;
  for (const auto& x : fs::directory_iterator(d)) onDisk.push_back(x.path());
  EXPECT_EQ(onDisk.size(), 3u);  // silent inserts and .tmp files gone
  const auto m = wavtest::read(fromU8(files[0]));
  const auto i1 = wavtest::read(fromU8(files[1]));
  const auto i2 = wavtest::read(fromU8(files[2]));
  ASSERT_EQ(m.frames(), i1.frames());
  ASSERT_EQ(m.frames(), i2.frames());
  ASSERT_GT(peak(i1.floats), 0.05f);
  ASSERT_GT(peak(i2.floats), 0.05f);
  for (size_t k = 0; k < m.floats.size(); ++k)
    ASSERT_NEAR(m.floats[k], i1.floats[k] + i2.floats[k], 1e-6f) << k;
}

TEST(Export, CancelDeletesFilesAndReportsCancelled) {
  const fs::path d = tmpDir("cancel");
  Engine e(kRate, nullptr);
  sineChannel(e);
  const int t = e.addTrack();
  ASSERT_GT(e.addPatternClip(t, 1, 0, int64_t{kRate} * 600, 0), 0);  // 10 min
  ASSERT_EQ(e.exportStart(u8(d / "x.wav"), 0, 2, 0, 0, true), 0);
  EXPECT_EQ(e.exportStart(u8(d / "y.wav"), 0, 2, 0, 0, false), -2);  // already exporting
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  ASSERT_EQ(e.exportCancel(), 0);
  EXPECT_EQ(e.exportState(), ExportJob::kCancelled);
  EXPECT_TRUE(fs::is_empty(d));
  EXPECT_EQ(e.exportFiles(), "");
  EXPECT_EQ(e.exportCancel(), -1);
}

TEST(Export, LivePositionAndModeRestoredAndRenderContinues) {
  const fs::path d = tmpDir("restore");
  Engine e(kRate, nullptr);
  const int p2 = e.createPattern();
  sineChannel(e, p2, 20, 96);  // frame 5000; only pattern 2 sounds, pattern 1 (current) is empty
  const int t = e.addTrack();
  ASSERT_GT(e.addPatternClip(t, p2, 0, kPatFrames, 0), 0);
  e.setSongMode(true);
  e.seek(3000);
  e.play();
  std::vector<float> buf(1024);
  e.renderOffline(buf.data(), 512);
  ASSERT_EQ(e.position(), 3512);
  ASSERT_EQ(e.exportStart(u8(d / "r.wav"), 2, 2, 1, 1, false), 0);  // pattern 1 range (silent)
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  EXPECT_EQ(peak(wavtest::read(d / "r.wav").floats), 0.f);
  EXPECT_EQ(e.position(), 3512);
  std::vector<float> after(4096 * 2);
  e.renderOffline(after.data(), 4096);
  EXPECT_EQ(e.position(), 3512 + 4096);  // still playing
  EXPECT_GT(peak(after), 0.01f);          // SONG mode back: pattern 2's clip plays its note at 5000
}

TEST(Export, TwoExportsAreByteIdentical) {
  const fs::path d = tmpDir("determinism");
  Engine e(kRate, nullptr);
  sineChannel(e, 1, 96 * 2, 96);
  e.fxSet(0, 0, 2);
  ASSERT_EQ(e.exportStart(u8(d / "a.wav"), 0, 2, 1, 0, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  ASSERT_EQ(e.exportStart(u8(d / "b.wav"), 0, 2, 1, 0, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  const auto a = wavtest::read(d / "a.wav"), b = wavtest::read(d / "b.wav");
  ASSERT_TRUE(a.ok);
  EXPECT_EQ(a.bytes, b.bytes);
}

TEST(Export, TenMinuteSongStreamsWithBoundedMemory) {
  const fs::path d = tmpDir("long");
  constexpr int kLowRate = 8000;
  Engine e(kLowRate, nullptr);
  sineChannel(e);
  const int t = e.addTrack();
  const int64_t len = int64_t{kLowRate} * 600;
  ASSERT_GT(e.addPatternClip(t, 1, 0, len, 0), 0);
  ASSERT_EQ(e.exportStart(u8(d / "l.wav"), 0, 2, 0, 1, false), 0);
  ASSERT_EQ(waitDone(e, 300000), ExportJob::kDone);
  EXPECT_EQ(wavtest::read(d / "l.wav").frames(), static_cast<uint64_t>(len));
  // One writer holding at most one block (4096 stereo 16-bit frames).
  EXPECT_GT(e.exportPeakBufferBytes(), 0u);
  EXPECT_LE(e.exportPeakBufferBytes(), size_t{ExportJob::kBlock} * 2 * 2);
}

TEST(ExportApi, ArgumentsAndFiles) {
  const fs::path d = tmpDir("api");
  MusianEngine* e = musian_create(kRate);
  ASSERT_NE(e, nullptr);
  const std::string p = u8(d / "api.wav");
  EXPECT_EQ(musian_export_start(e, nullptr, 0, 2, 1, 1, 0), -1);
  EXPECT_EQ(musian_export_start(e, p.c_str(), 3, 2, 1, 1, 0), -1);
  EXPECT_EQ(musian_export_start(e, p.c_str(), 0, 3, 1, 1, 0), -1);
  EXPECT_EQ(musian_export_start(e, p.c_str(), 0, 2, 2, 1, 0), -1);
  EXPECT_EQ(musian_export_start(e, p.c_str(), 0, 2, 1, 2, 0), -1);
  EXPECT_EQ(musian_export_start(e, u8(d / "missing" / "x.wav").c_str(), 0, 2, 1, 1, 0), -3);
  EXPECT_EQ(musian_export_state(e), 0);
  ASSERT_EQ(musian_export_start(e, p.c_str(), 0, 1, 1, 1, 0), 0);
  while (musian_export_state(e) == 1) std::this_thread::sleep_for(std::chrono::milliseconds(2));
  EXPECT_EQ(musian_export_state(e), 2);
  EXPECT_FLOAT_EQ(musian_export_progress(e), 1.f);
  const int len = musian_export_files(e, nullptr, 0);
  EXPECT_EQ(len, static_cast<int>(p.size()));
  std::vector<char> buf(static_cast<size_t>(len) + 1);
  EXPECT_EQ(musian_export_files(e, buf.data(), len + 1), len);
  EXPECT_EQ(std::string(buf.data()), p);
  char small[4];
  EXPECT_EQ(musian_export_files(e, small, 4), len);
  EXPECT_EQ(std::string(small), p.substr(0, 3));
  EXPECT_EQ(wavtest::read(d / "api.wav").channels, 1);
  EXPECT_EQ(musian_export_set_insert_name(e, 0, "x"), -1);
  EXPECT_EQ(musian_export_set_insert_name(e, 5, "Drums"), 0);
  musian_destroy(e);
}

TEST(Export, SongWithAudioClipAndSendEqualsRenderOffline) {
  const fs::path d = tmpDir("songaudio");
  const fs::path src = d / "src.wav";
  {
    musian::WavWriter w;
    ASSERT_TRUE(w.open(src, kRate, 2, musian::WavWriter::kFloat32));
    std::vector<float> L(24000), R(24000);
    for (size_t i = 0; i < L.size(); ++i) L[i] = R[i] = 0.3f * std::sin(0.05f * static_cast<float>(i));
    ASSERT_TRUE(w.write(L.data(), R.data(), 24000));
    ASSERT_TRUE(w.finish());
  }
  auto build = [&](Engine& e) {
    const int t = e.addTrack();
    ASSERT_GT(e.loadClip(t, u8(src), 1000), 0);
    ASSERT_EQ(e.routeTrack(t, 2), 0);
    ASSERT_EQ(e.mixerSend(2, 3, 0.5f, false), 0);
    sineChannel(e);
    const int pt = e.addTrack();
    ASSERT_GT(e.addPatternClip(pt, 1, 0, 20000, 0), 0);
  };
  Engine a(kRate, nullptr);
  build(a);
  ASSERT_EQ(a.exportStart(u8(d / "s.wav"), 2, 2, 0, 1, false), 0);
  ASSERT_EQ(waitDone(a), ExportJob::kDone);
  const auto w = wavtest::read(d / "s.wav");
  ASSERT_EQ(w.frames(), 25000u);

  Engine b(kRate, nullptr);
  build(b);
  b.setSongMode(true);
  b.play();
  std::vector<float> ref(25000 * 2);
  b.renderOffline(ref.data(), 25000);
  ASSERT_GT(peak(ref), 0.05f);
  ASSERT_EQ(w.floats.size(), ref.size());
  for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << i;
}

TEST(Export, LiveRenderAdvancesAfterCancel) {
  const fs::path d = tmpDir("cancellive");
  Engine e(kRate, nullptr);
  sineChannel(e);
  const int t = e.addTrack();
  ASSERT_GT(e.addPatternClip(t, 1, 0, int64_t{kRate} * 600, 0), 0);
  ASSERT_EQ(e.exportStart(u8(d / "x.wav"), 0, 2, 0, 0, false), 0);
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  ASSERT_EQ(e.exportCancel(), 0);
  e.play();
  std::vector<float> buf(4096 * 2);
  e.renderOffline(buf.data(), 4096);
  EXPECT_EQ(e.position(), 4096);
  EXPECT_GT(peak(buf), 0.01f);
}

TEST(Export, MetersStayQuietDuringExport) {
  const fs::path d = tmpDir("meters");
  Engine e(kRate, nullptr);
  sineChannel(e);
  float m[ExportJob::kInserts * 2 + 2];
  e.mixerPeaks(m);
  ASSERT_EQ(e.exportStart(u8(d / "p.wav"), 2, 2, 1, 1, false), 0);
  ASSERT_EQ(waitDone(e), ExportJob::kDone);
  ASSERT_GT(peak(wavtest::read(d / "p.wav").floats), 0.05f);
  float l = 1, r = 1;
  e.masterPeak(&l, &r);
  EXPECT_EQ(l, 0.f);
  EXPECT_EQ(r, 0.f);
  ASSERT_EQ(e.mixerPeaks(m), 0);
  for (float x : m) EXPECT_EQ(x, 0.f);
}

TEST(Export, SongWithAutomationEqualsRenderOffline) {
  const fs::path d = tmpDir("automation");
  auto build = [&](Engine& e) {
    const int ch = sineChannel(e, 1, 0, 384);
    ASSERT_EQ(e.routeChannel(ch, 1), 0);
    const int pt = e.addTrack();
    ASSERT_GT(e.addPatternClip(pt, 1, 0, 30000, 0), 0);
    const int at = e.addTrack();
    const float t[3] = {0, 40, 96}, v[3] = {0.1f, 0.9f, 0.3f}, ten[3] = {0.5f, 0, 0};
    const int ty[3] = {musian::kCurveSingle, musian::kCurveHold, musian::kCurveSingle};
    const int vol = e.automationCreate({musian::kAutoChannelVolume, ch, 0, 0});
    ASSERT_EQ(e.automationSetPoints(vol, t, v, ten, ty, 3), 0);
    ASSERT_GT(e.addAutomationClip(at, vol, 0, 30000, 0), 0);
    const int pan = e.automationCreate({musian::kAutoInsertPan, 1, 0, 0});
    ASSERT_EQ(e.automationSetPoints(pan, t, v, nullptr, nullptr, 3), 0);
    ASSERT_GT(e.addAutomationClip(at, pan, 1000, 20000, 500), 0);
  };
  Engine a(kRate, nullptr);
  build(a);
  ASSERT_EQ(a.exportStart(u8(d / "a.wav"), 2, 2, 0, 1, true), 0);
  ASSERT_EQ(waitDone(a), ExportJob::kDone);
  const auto files = lines(a.exportFiles());
  ASSERT_EQ(files.size(), 2u);  // Master + insert 1 (stitched across control ticks)
  const auto w = wavtest::read(fromU8(files[0]));
  const auto ins = wavtest::read(fromU8(files[1]));
  ASSERT_EQ(w.frames(), 30000u);
  for (size_t k = 0; k < w.floats.size(); ++k) ASSERT_NEAR(w.floats[k], ins.floats[k], 1e-6f) << k;

  Engine b(kRate, nullptr);
  build(b);
  b.setSongMode(true);
  b.play();
  std::vector<float> ref(30000 * 2);
  b.renderOffline(ref.data(), 30000);
  ASSERT_GT(peak(ref), 0.05f);
  ASSERT_EQ(w.floats.size(), ref.size());
  for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << i;
}

TEST(Export, AfterLivePlaybackWithFxAutomationEqualsCleanRender) {
  const fs::path d = tmpDir("fxauto");
  auto build = [&](Engine& e) {
    const int ch = sineChannel(e, 1, 0, 384);
    ASSERT_EQ(e.routeChannel(ch, 1), 0);
    ASSERT_EQ(e.fxSet(1, 0, 1), 0);  // filter
    const int pt = e.addTrack();
    ASSERT_GT(e.addPatternClip(pt, 1, 0, 30000, 0), 0);
    const int at = e.addTrack();
    const float t[2] = {0, 96}, v[2] = {0.1f, 0.9f};
    const int cut = e.automationCreate({musian::kAutoFxParam, 1, 0, 1});
    ASSERT_EQ(e.automationSetPoints(cut, t, v, nullptr, nullptr, 2), 0);
    ASSERT_GT(e.addAutomationClip(at, cut, 0, 30000, 0), 0);
    e.setSongMode(true);
  };
  Engine a(kRate, nullptr);
  build(a);
  a.play();
  std::vector<float> live(1000 * 2);
  a.renderOffline(live.data(), 1000);  // stops mid control tick, ramps in flight
  a.stop();
  ASSERT_EQ(a.exportStart(u8(d / "a.wav"), 2, 2, 0, 1, false), 0);
  ASSERT_EQ(waitDone(a), ExportJob::kDone);
  const auto w = wavtest::read(d / "a.wav");
  ASSERT_TRUE(w.ok);

  Engine b(kRate, nullptr);
  build(b);
  b.play();
  std::vector<float> ref(30000 * 2);
  b.renderOffline(ref.data(), 30000);
  ASSERT_EQ(w.floats.size(), ref.size());
  for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << i;
}
