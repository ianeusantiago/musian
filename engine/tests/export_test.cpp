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

namespace {
// A song of 40000 frames (bar at 120 BPM: 96000) with sounds that ring on:
// a long sample, a synth note with a long release, a kick with a long decay.
struct TailSong {
  static constexpr int64_t kRange = 40000;
  int sample = 0, synth = 0, kick = 0, track = 0;
  TailSong(Engine& e, const fs::path& dir) {
    const std::string wav = u8(dir / "long.wav");
    std::vector<float> x(kRate * 3);
    for (size_t i = 0; i < x.size(); ++i) x[i] = 0.4f * static_cast<float>(std::sin(static_cast<double>(i) * 0.03));
    musian::WavWriter w;
    EXPECT_TRUE(w.open(fromU8(wav), kRate, 2, musian::WavWriter::kFloat32));
    EXPECT_TRUE(w.write(x.data(), x.data(), static_cast<int>(x.size())));
    EXPECT_TRUE(w.finish());
    sample = e.addChannel(wav);
    EXPECT_EQ(e.setStep(sample, 1, true), 0);
    EXPECT_EQ(e.setInsParam(sample, 5, 1, 0.5f), 0);  // the filter runs, resonant
    EXPECT_EQ(e.routeChannel(sample, 1), 0);
    synth = sineChannel(e, 1, 0, 384);
    e.synthParam(synth, musian::synth::kAmpRelease, 0.6f);
    kick = e.addInstrumentChannel(2);
    EXPECT_EQ(e.setStep(kick, 5, true), 0);
    e.instrumentParam(kick, 3, 0.9f);
    EXPECT_EQ(e.fxSet(1, 0, 1), 0);  // filter
    track = e.addTrack();
    EXPECT_GT(e.addPatternClip(track, 1, 0, kRange, 0), 0);
    e.setSongMode(true);
  }
  void automate(Engine& e, musian::AutoTarget t, std::vector<float> ticks, std::vector<float> values) const {
    const int id = e.automationCreate(t);
    ASSERT_GT(id, 0) << t.kind;
    ASSERT_EQ(e.automationSetPoints(id, ticks.data(), values.data(), nullptr, nullptr, static_cast<int>(ticks.size())), 0);
    ASSERT_GT(e.addAutomationClip(track, id, 0, kRange, 0), 0);
  }
};
wavtest::Wav exportTo(Engine& e, const fs::path& p, int range) {
  EXPECT_EQ(e.exportStart(u8(p), 2, 2, range, 0, false), 0);
  EXPECT_EQ(waitDone(e), ExportJob::kDone);
  return wavtest::read(p);
}
constexpr float kRangeTicks = 160.f;  // 40000 frames
}  // namespace

// The tail sounds like playback going on past the song's end: every automated
// value stays where the end of the range left it.
TEST(Export, TailKeepsEveryAutomatedValue) {
  const fs::path d = tmpDir("tailauto");
  const int kinds[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 20};
  for (const int kind : kinds)
    for (const bool loop : {false, true}) {
      SCOPED_TRACE(kind);
      const auto build = [&](Engine& e) {
        const TailSong s(e, d);
        musian::AutoTarget t{kind, s.sample, 0, 0};
        if (kind == 3 || kind == 4) t.a = 1;
        if (kind == 5) t = {kind, 1, 0, 1};  // cutoff
        if (kind == 6) t = {kind, s.synth, musian::synth::kFilterCutoff, 0};
        if (kind == 7) t.a = 0;
        if (kind == 20) t = {kind, s.kick, 8, 0};  // output
        s.automate(e, t, {0, 60, 120}, {0.95f, 0.5f, 0.3f});  // settled before the end
      };
      Engine a(kRate, nullptr);
      build(a);
      if (loop) ASSERT_EQ(a.setLoop(9000, 20000, true), 0);  // an export plays straight through
      const auto w = exportTo(a, d / "a.wav", 0);
      ASSERT_TRUE(w.ok);
      ASSERT_GT(w.frames(), static_cast<uint64_t>(TailSong::kRange) + 20000);
      Engine b(kRate, nullptr);
      build(b);
      b.play();
      std::vector<float> ref(w.floats.size());
      b.renderOffline(ref.data(), static_cast<int>(ref.size() / 2));
      // Not to the bit: a synth's long release differs by 2e-7 in a tail, automated or not.
      for (size_t i = 0; i < ref.size(); ++i) ASSERT_NEAR(w.floats[i], ref[i], 1e-6f) << "frame " << i / 2;
    }
}

// Faded out exactly at the end: nothing is left to wait for.
TEST(Export, TailEndsAfterAFadeToZero) {
  const fs::path d = tmpDir("tailfade");
  for (const int kind : {0, 3, 7, 11})
    for (const float end : {kRangeTicks, 100.f}) {
      SCOPED_TRACE(kind);
      Engine e(kRate, nullptr);
      const TailSong s(e, d);
      e.setChannelMute(s.synth, true);
      e.setChannelMute(s.kick, true);
      const int a = kind == 3 ? 1 : kind == 7 ? 0 : s.sample;
      s.automate(e, {kind, a, 0, 0}, {0, end}, {0.8f, 0.f});
      const auto w = exportTo(e, d / "a.wav", 0);
      ASSERT_TRUE(w.ok);
      EXPECT_LE(w.frames(), static_cast<uint64_t>(TailSong::kRange) + 9600 + 64) << end;
      float after = 0;
      for (size_t i = (TailSong::kRange + 64) * 2; i < w.floats.size(); ++i) after = std::max(after, std::fabs(w.floats[i]));
      EXPECT_LT(after, 3.2e-5f);
    }
}

// The tail equals playback when a clip ends off the 64-frame grid, before the
// range's end, right at it, or inside its last control tick.
TEST(Export, TailEqualsPlaybackAfterClipsThatEnd) {
  const fs::path d = tmpDir("tailends");
  for (const int64_t end : {int64_t{20011}, TailSong::kRange - 5, TailSong::kRange}) {
    SCOPED_TRACE(end);
    const auto build = [&](Engine& e) {
      const TailSong s(e, d);
      e.setChannelMute(s.synth, true);
      for (const musian::AutoTarget t : {musian::AutoTarget{musian::kAutoChannelVolume, s.sample, 0, 0},
                                         musian::AutoTarget{musian::kAutoInsertVolume, 1, 0, 0},
                                         musian::AutoTarget{musian::kAutoFxParam, 1, 0, 1}}) {
        const int id = e.automationCreate(t);
        const float ticks[2] = {0, 170}, v[2] = {0.9f, 0.3f};
        ASSERT_EQ(e.automationSetPoints(id, ticks, v, nullptr, nullptr, 2), 0);
        ASSERT_GT(e.addAutomationClip(s.track, id, 0, end, 0), 0);
      }
    };
    Engine a(kRate, nullptr), b(kRate, nullptr);
    build(a);
    build(b);
    const auto w = exportTo(a, d / "a.wav", 0);
    ASSERT_TRUE(w.ok);
    b.play();
    std::vector<float> ref(w.floats.size());
    b.renderOffline(ref.data(), static_cast<int>(ref.size() / 2));
    for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << "frame " << i / 2;
  }
}

// A jump back at the very end (a repeating shape) is not part of the range.
TEST(Export, TailIgnoresAJumpAtTheRangeEnd) {
  const fs::path d = tmpDir("tailjump");
  std::vector<float> first;
  for (const bool jump : {false, true}) {
    Engine e(kRate, nullptr);
    const TailSong s(e, d);
    std::vector<float> t = {0, kRangeTicks}, v = {0.2f, 0.7f};
    if (jump) t.push_back(kRangeTicks), v.push_back(0.f);
    s.automate(e, {musian::kAutoChannelVolume, s.sample, 0, 0}, t, v);
    const auto w = exportTo(e, d / "a.wav", 0);
    ASSERT_TRUE(w.ok);
    if (first.empty()) first = w.floats;
    EXPECT_EQ(w.floats, first);
  }
}

// PAT exports play the knobs; live values and readouts are back afterwards.
TEST(Export, TailOfAPatternAndLiveValuesAfterwards) {
  const fs::path d = tmpDir("tailpat");
  const auto build = [&](Engine& e, bool automated) {
    const TailSong s(e, d);
    ASSERT_EQ(e.setPatternLength(4), 0);
    if (automated) s.automate(e, {musian::kAutoChannelVolume, s.sample, 0, 0}, {0, kRangeTicks}, {0.9f, 0.1f});
  };
  Engine a(kRate, nullptr), b(kRate, nullptr), twin(kRate, nullptr);
  build(a, true);
  build(b, false);
  build(twin, true);
  EXPECT_EQ(exportTo(a, d / "a.wav", 1).floats, exportTo(b, d / "b.wav", 1).floats);
  for (Engine* e : {&a, &twin}) {
    e->play();
    std::vector<float> out(20000 * 2);
    e->renderOffline(out.data(), 20000);
    e->stop();
    for (int i = 0; i < 60; ++i) e->renderOffline(out.data(), 20000);  // all silent
    ASSERT_EQ(e->setChannelVolume(1, 0.6f), 0);  // the knob moves last
    e->renderOffline(out.data(), 4800);
  }
  const float before = a.automationValue({musian::kAutoChannelVolume, 1, 0, 0});
  exportTo(a, d / "a.wav", 0);
  EXPECT_EQ(a.automationValue({musian::kAutoChannelVolume, 1, 0, 0}), before);
  std::vector<float> x(4800 * 2), y(4800 * 2);
  for (Engine* e : {&a, &twin}) ASSERT_EQ(e->previewChannel(1), 0);
  a.renderOffline(x.data(), 4800);
  twin.renderOffline(y.data(), 4800);
  ASSERT_GT(peak(y), 0.05f);
  EXPECT_EQ(x, y);
}

// The send level (kind 15) is held too, whatever the link: post or pre-fader
// (then the source's fader may be down), and through a track delay.
TEST(Export, TailKeepsTheSendLevel) {
  const fs::path d = tmpDir("tailsend");
  for (const bool pre : {false, true})
    for (const float delay : {0.f, 180.f})
      for (const float end : {0.3f, 0.f}) {
        SCOPED_TRACE(::testing::Message() << "pre " << pre << ", delay " << delay << ", end " << end);
        const auto build = [&](Engine& e) {
          const TailSong s(e, d);
          e.setChannelMute(s.synth, true);
          e.setChannelMute(s.kick, true);
          ASSERT_EQ(e.mixerToMaster(1, false), 0);  // heard through the send only
          ASSERT_EQ(e.mixerSend(1, 40, 1.f, false), 0);
          if (pre) {
            ASSERT_EQ(e.mixerSendPre(1, 40, true), 0);
            ASSERT_EQ(e.setInsertVolume(1, 0.f), 0);
          }
          ASSERT_EQ(e.setInsertDelay(1, delay), 0);
          if (end > 0.f) s.automate(e, {musian::kAutoSendLevel, 1, 40, 0}, {0, 60, 120}, {0.8f, 0.5f, end});
          else s.automate(e, {musian::kAutoSendLevel, 1, 40, 0}, {0, kRangeTicks}, {0.8f, 0.f});
        };
        Engine a(kRate, nullptr);
        build(a);
        const auto w = exportTo(a, d / "a.wav", 0);
        ASSERT_TRUE(w.ok);
        ASSERT_GT(peak(w.floats), 0.01f);
        if (end == 0.f) {  // closed at the end: nothing left to wait for, not even in the delay
          EXPECT_LE(w.frames(), static_cast<uint64_t>(TailSong::kRange) + 9600 + 64);
          float after = 0;
          for (size_t i = (TailSong::kRange + 64) * 2; i < w.floats.size(); ++i) after = std::max(after, std::fabs(w.floats[i]));
          EXPECT_LT(after, 3.2e-5f);
          continue;
        }
        ASSERT_GT(w.frames(), static_cast<uint64_t>(TailSong::kRange) + 20000);
        Engine b(kRate, nullptr);
        build(b);
        b.play();
        std::vector<float> ref(w.floats.size());
        b.renderOffline(ref.data(), static_cast<int>(ref.size() / 2));
        for (size_t i = 0; i < ref.size(); ++i) ASSERT_NEAR(w.floats[i], ref[i], 1e-6f) << "frame " << i / 2;
      }
}

// The same for the send level, over every kind of link.
TEST(Export, TailEqualsPlaybackAfterSendLevelClipsThatEnd) {
  const fs::path d = tmpDir("tailsendends");
  for (const bool pre : {false, true})
    for (const float delay : {0.f, 180.f})
      for (const int64_t end : {int64_t{20011}, TailSong::kRange - 5, TailSong::kRange}) {
        SCOPED_TRACE(::testing::Message() << "pre " << pre << ", delay " << delay << ", end " << end);
        const auto build = [&](Engine& e) {
          const TailSong s(e, d);
          e.setChannelMute(s.synth, true);
          ASSERT_EQ(e.mixerToMaster(1, false), 0);
          ASSERT_EQ(e.mixerSend(1, 40, 1.f, false), 0);
          if (pre) {
            ASSERT_EQ(e.mixerSendPre(1, 40, true), 0);
            ASSERT_EQ(e.setInsertVolume(1, 0.f), 0);
          }
          ASSERT_EQ(e.setInsertDelay(1, delay), 0);
          const int id = e.automationCreate({musian::kAutoSendLevel, 1, 40, 0});
          const float ticks[2] = {0, 170}, v[2] = {0.9f, 0.3f};
          ASSERT_EQ(e.automationSetPoints(id, ticks, v, nullptr, nullptr, 2), 0);
          ASSERT_GT(e.addAutomationClip(s.track, id, 0, end, 0), 0);
        };
        Engine a(kRate, nullptr), b(kRate, nullptr);
        build(a);
        build(b);
        const auto w = exportTo(a, d / "a.wav", 0);
        ASSERT_TRUE(w.ok);
        ASSERT_GT(w.frames(), static_cast<uint64_t>(TailSong::kRange) + 20000);
        b.play();
        std::vector<float> ref(w.floats.size());
        b.renderOffline(ref.data(), static_cast<int>(ref.size() / 2));
        for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << "frame " << i / 2;
      }
}

// Faded to 0 at the range's end: only what comes after the fader is over. A
// pre-fader send goes on into its effect, a delay line plays what it holds,
// also when more silence than the tail waits for comes first.
TEST(Export, TailAfterAFadePlaysWhatTheFaderDoesNotTouch) {
  const fs::path d = tmpDir("tailprefade");
  struct Case {
    int fx;         // on insert 40, fed pre-fader; 0: no send
    float delay;    // of insert 1, ms
    int from, to;   // where the sample sounds
    int64_t heard;  // first frame of that in the export
  };
  constexpr int64_t kRange = TailSong::kRange;
  for (const Case c : {Case{2, 0.f, 76800, 86400, 76800}, Case{3, 0.f, 76800, 86400, 76800},
                       Case{3, 180.f, 76800, 86400, 85440}, Case{0, 500.f, 34000, 38000, 58000}}) {
    SCOPED_TRACE(::testing::Message() << "fx " << c.fx << ", delay " << c.delay);
    const std::string wav = u8(d / "late.wav");
    std::vector<float> x(kRate * 3);
    for (int i = c.from; i < c.to; ++i) x[static_cast<size_t>(i)] = 0.5f * static_cast<float>(std::sin(i * 0.03));
    musian::WavWriter ww;
    ASSERT_TRUE(ww.open(fromU8(wav), kRate, 2, musian::WavWriter::kFloat32));
    ASSERT_TRUE(ww.write(x.data(), x.data(), static_cast<int>(x.size())));
    ASSERT_TRUE(ww.finish());
    const auto build = [&](Engine& e) {
      const int ch = e.addChannel(wav);
      ASSERT_GT(ch, 0);
      ASSERT_EQ(e.setStep(ch, 0, true), 0);
      ASSERT_EQ(e.routeChannel(ch, 1), 0);
      if (c.fx) {
        ASSERT_EQ(e.mixerSend(1, 40, 0.7f, false), 0);
        ASSERT_EQ(e.mixerSendPre(1, 40, true), 0);
        ASSERT_EQ(e.fxSet(40, 0, c.fx), 0);
      }
      ASSERT_EQ(e.setInsertDelay(1, c.delay), 0);
      const int track = e.addTrack(), id = e.automationCreate({musian::kAutoInsertVolume, 1, 0, 0});
      const float ticks[3] = {0, 155, kRangeTicks}, v[3] = {0.8f, 0.8f, 0.f};
      ASSERT_EQ(e.automationSetPoints(id, ticks, v, nullptr, nullptr, 3), 0);
      ASSERT_GT(e.addPatternClip(track, 1, 0, kRange, 0), 0);
      ASSERT_GT(e.addAutomationClip(track, id, 0, kRange, 0), 0);
      e.setSongMode(true);
    };
    Engine a(kRate, nullptr), b(kRate, nullptr);
    build(a);
    build(b);
    const auto w = exportTo(a, d / "a.wav", 0);
    ASSERT_TRUE(w.ok);
    b.play();
    std::vector<float> ref(w.floats.size());
    b.renderOffline(ref.data(), static_cast<int>(ref.size() / 2));
    for (size_t i = 0; i < ref.size(); ++i) ASSERT_EQ(w.floats[i], ref[i]) << "frame " << i / 2;
    const int64_t end = c.heard + c.to - c.from;
    ASSERT_GE(static_cast<int64_t>(w.frames()), end);
    const auto part = [&](int64_t f0, int64_t f1) {
      return peak(std::vector<float>(w.floats.begin() + f0 * 2, w.floats.begin() + f1 * 2));
    };
    EXPECT_LT(part(kRange, c.heard - 64), 1e-5f);  // the gap
    EXPECT_GT(part(c.heard, end), 0.01f);
    if (!c.fx) EXPECT_LE(static_cast<int64_t>(w.frames()), end + 9600 + 1024);  // nothing is waited for after it
  }
}

// Stopped under an automation clip: a knob moved by hand stays through an export.
TEST(Export, KnobMovedUnderAClipSurvivesAnExport) {
  const fs::path d = tmpDir("knobclip");
  for (const int range : {0, 1})
    for (const bool exports : {false, true}) {
      SCOPED_TRACE(range);
      Engine e(kRate, nullptr);
      const TailSong s(e, d);
      const musian::AutoTarget vol{musian::kAutoChannelVolume, s.sample, 0, 0};
      s.automate(e, vol, {0, kRangeTicks}, {0.9f, 0.7f});
      s.automate(e, {musian::kAutoInsertVolume, 1, 0, 0}, {0}, {0.8f});
      std::vector<float> out(4800 * 2);
      ASSERT_EQ(e.seek(25000), 0);
      e.renderOffline(out.data(), 4800);  // evaluated where the playhead stands
      ASSERT_NEAR(e.automationValue(vol), 0.775f, 0.01f);
      ASSERT_EQ(e.setChannelVolume(s.sample, 0.05f), 0);
      ASSERT_EQ(e.setInsertVolume(1, 1.f), 0);
      e.renderOffline(out.data(), 4800);
      if (exports) {
        ASSERT_GT(exportTo(e, d / "a.wav", range).frames(), 0u);
        EXPECT_EQ(e.position(), 25000);
      }
      e.renderOffline(out.data(), 4800);
      ASSERT_EQ(e.previewChannel(s.sample), 0);
      e.renderOffline(out.data(), 4800);
      EXPECT_GT(peak(out), 0.005f);
      EXPECT_LT(peak(out), 0.03f);
      ASSERT_EQ(e.seek(30000), 0);  // a seek applies the automation again
      e.renderOffline(out.data(), 4800);
      ASSERT_EQ(e.previewChannel(s.sample), 0);
      e.renderOffline(out.data(), 4800);
      EXPECT_GT(peak(out), 0.1f);
    }
}
