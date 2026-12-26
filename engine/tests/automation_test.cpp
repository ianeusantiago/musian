#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <functional>
#include <thread>
#include <vector>

#include "core/automation.h"
#include "engine.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "synth/synth_params.h"
#include "test_dir.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::AutoTarget;
using musian::Engine;

namespace {
constexpr int kRate = 48000;
constexpr double kFpb = 24000.0;          // 120 BPM
constexpr float kDc = 0.5f;

std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
fs::path writeSample(const std::string& name, const std::function<float(int)>& f, int frames = 48000) {
  // One folder per test: ctest runs each test in its own process, in
  // parallel, and a shared dc.wav was rewritten under a running test.
  fs::path d = processTempDir() / "automation" /
               ::testing::UnitTest::GetInstance()->current_test_info()->name();
  fs::create_directories(d);
  const fs::path p = d / name;
  musian::WavWriter w;
  EXPECT_TRUE(w.open(p, kRate, 1, musian::WavWriter::kFloat32));
  std::vector<float> L(static_cast<size_t>(frames));
  for (int i = 0; i < frames; ++i) L[static_cast<size_t>(i)] = f(i);
  EXPECT_TRUE(w.write(L.data(), L.data(), frames));
  EXPECT_TRUE(w.finish());
  return p;
}
// SONG setup: a DC sampler channel hit at frame 0 by a pattern clip on track 1.
struct Song {
  Engine e{kRate, nullptr};
  int ch = 0, patTrack = 0, track = 0;
  explicit Song(const std::function<float(int)>& sample = [](int) { return kDc; }, const char* name = "dc.wav") {
    ch = e.addChannel(u8(writeSample(name, sample)));
    EXPECT_GT(ch, 0);
    EXPECT_EQ(e.setStep(ch, 0, true), 0);
    patTrack = e.addTrack();
    EXPECT_GT(e.addPatternClip(patTrack, 1, 0, 96000, 0), 0);
    track = e.addTrack();
    e.setSongMode(true);
  }
  int automation(AutoTarget t, std::vector<float> ticks, std::vector<float> vals, std::vector<int> types = {},
                 std::vector<float> tens = {}) {
    const int id = e.automationCreate(t);
    EXPECT_GT(id, 0);
    if (types.empty()) types.assign(ticks.size(), musian::kCurveSingle);
    if (tens.empty()) tens.assign(ticks.size(), 0.f);
    EXPECT_EQ(e.automationSetPoints(id, ticks.data(), vals.data(), tens.data(), types.data(),
                                    static_cast<int>(ticks.size())),
              0);
    return id;
  }
  std::vector<float> render(int frames) {
    std::vector<float> out(static_cast<size_t>(frames) * 2);
    e.renderOffline(out.data(), frames);
    return out;
  }
};
AutoTarget chVol(int ch) { return {musian::kAutoChannelVolume, ch, 0, 0}; }
double rms(const std::vector<float>& v, size_t from) {
  double s = 0;
  for (size_t i = from; i < v.size(); ++i) s += double(v[i]) * v[i];
  return std::sqrt(s / double(v.size() - from));
}
}  // namespace

TEST(AutomationCurve, VectorsForEveryType) {
  struct Row {
    int type;
    float tension;
    float v[7];
  };
  // x = 0, .25, .5, .75, 1, .3, .6 for v0 = 0.2, v1 = 0.8.
  const Row rows[] = {
      {0, -1, {0.200000f, 0.704538f, 0.750202f, 0.778807f, 0.800000f, 0.716168f, 0.762886f}},
      {0, 0, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.380000f, 0.560000f}},
      {0, 1, {0.200000f, 0.200009f, 0.202344f, 0.260068f, 0.800000f, 0.200039f, 0.210078f}},
      {1, -1, {0.200000f, 0.475101f, 0.500000f, 0.524899f, 0.800000f, 0.481443f, 0.508252f}},
      {1, 0, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.380000f, 0.560000f}},
      {1, 1, {0.200000f, 0.201172f, 0.500000f, 0.798828f, 0.800000f, 0.205039f, 0.749668f}},
      {2, -1, {0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f}},
      {2, 0, {0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f}},
      {2, 1, {0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.200000f}},
      {3, -1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.373077f, 0.557692f}},
      {3, 0, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.350000f, 0.500000f}},
      {3, 1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.373077f, 0.557692f}},
      {4, -1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.380554f, 0.558892f}},
      {4, 0, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.365600f, 0.552800f}},
      {4, 1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.380554f, 0.558892f}},
      {5, -1, {0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.800000f, 0.800000f, 0.800000f}},
      {5, 0, {0.200000f, 0.200000f, 0.800000f, 0.800000f, 0.800000f, 0.200000f, 0.800000f}},
      {5, 1, {0.200000f, 0.200000f, 0.200000f, 0.200000f, 0.800000f, 0.800000f, 0.800000f}},
      {6, -1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.522658f, 0.648168f}},
      {6, 0, {0.200000f, 0.500000f, 0.500000f, 0.500000f, 0.800000f, 0.522658f, 0.471832f}},
      {6, 1, {0.200000f, 0.350000f, 0.500000f, 0.650000f, 0.800000f, 0.237342f, 0.471832f}},
      {7, -1, {0.200000f, 0.287868f, 0.500000f, 0.712132f, 0.800000f, 0.323664f, 0.592705f}},
      {7, 0, {0.200000f, 0.287868f, 0.500000f, 0.712132f, 0.800000f, 0.323664f, 0.592705f}},
      {7, 1, {0.200000f, 0.287868f, 0.500000f, 0.712132f, 0.800000f, 0.323664f, 0.592705f}},
  };
  const float xs[7] = {0.f, .25f, .5f, .75f, 1.f, .3f, .6f};
  for (const Row& r : rows)
    for (int i = 0; i < 7; ++i) {
      EXPECT_NEAR(musian::evalCurve(r.type, r.tension, .2f, .8f, xs[i]), r.v[i], 1e-4)
          << "type " << r.type << " tension " << r.tension << " x " << xs[i];
      EXPECT_NEAR(musian_automation_eval(r.type, r.tension, .2f, .8f, xs[i]), r.v[i], 1e-4);
    }
}

TEST(AutomationCurve, CoincidentPointsLaterWinsAtAndAfterTheTime) {
  musian::Automation a;
  a.points = {{0, 0.1f}, {10, 0.3f}, {10, 0.9f}, {20, 0.9f}};
  EXPECT_NEAR(musian::evalAutomation(a, 5), 0.2f, 1e-5);
  EXPECT_FLOAT_EQ(musian::evalAutomation(a, 10), 0.9f);
  EXPECT_FLOAT_EQ(musian::evalAutomation(a, 15), 0.9f);
  EXPECT_FLOAT_EQ(musian::evalAutomation(a, -1), 0.1f);
  EXPECT_FLOAT_EQ(musian::evalAutomation(a, 99), 0.9f);
  musian::Automation none;
  EXPECT_EQ(musian::evalAutomation(none, 0), -1.f);
}

TEST(Automation, BadTargetsAndArgs) {
  Song s;
  EXPECT_EQ(s.e.automationCreate({musian::kAutoChannelVolume, 999, 0, 0}), -1);
  EXPECT_EQ(s.e.automationCreate({musian::kAutoInsertVolume, 65, 0, 0}), -1);
  EXPECT_EQ(s.e.automationCreate({musian::kAutoFxParam, 1, 0, 0}), -1);  // empty slot
  EXPECT_EQ(s.e.automationCreate({musian::kAutoSynthParam, s.ch, 0, 0}), -1);  // not a synth
  EXPECT_EQ(s.e.automationCreate({99, 0, 0, 0}), -1);
  EXPECT_EQ(s.e.automationCreate({musian::kAutoTempo, 1, 0, 0}), -1);
  EXPECT_GT(s.e.automationCreate({musian::kAutoTempo, 0, 0, 0}), 0);  // inert in the engine
  const int id = s.e.automationCreate(chVol(s.ch));
  ASSERT_GT(id, 0);
  const float t[2] = {0, 10}, bad[2] = {0.5f, 1.5f};
  EXPECT_EQ(s.e.automationSetPoints(id, t, bad, nullptr, nullptr, 2), -1);
  EXPECT_EQ(s.e.automationSetPoints(id + 100, t, t, nullptr, nullptr, 2), -1);
  EXPECT_EQ(s.e.addAutomationClip(s.track, id + 100, 0, 100, 0), -1);
  EXPECT_EQ(s.e.addAutomationClip(12345, id, 0, 100, 0), Engine::kUnknownTrack);
  EXPECT_EQ(s.e.automationValue(chVol(s.ch)), -1.f);
}

TEST(Automation, FlatClipHoldsValue) {
  Song s;
  const int id = s.automation(chVol(s.ch), {0, 384}, {0.4f, 0.4f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(4096);
  for (int f = 0; f < 4096; ++f) ASSERT_NEAR(out[2 * f], kDc * 0.4f * 1.25f, 1e-5) << f;
  EXPECT_NEAR(s.e.automationValue(chVol(s.ch)), 0.4f, 1e-6);
}

TEST(Automation, RampOnChannelVolumeStepsPerControlTick) {
  Song s;
  const int id = s.automation(chVol(s.ch), {0, 96}, {0.f, 1.f});  // 0..1 over one beat
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(4096);
  for (int f = 0; f < 4096; ++f) {
    const double v = double(f - f % 64) / kFpb;
    ASSERT_NEAR(out[2 * f], kDc * v * 1.25, 1e-5) << f;
  }
}

TEST(Automation, HoldJumpLandsOnTheRightTickInsideABlock) {
  Song s;
  // Jump at tick 10 = frame 2500: first control tick at or after it is 2560.
  const int id = s.automation(chVol(s.ch), {0, 10, 20}, {0.2f, 0.8f, 0.8f},
                              {musian::kCurveHold, musian::kCurveHold, musian::kCurveSingle});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(4096);
  EXPECT_NEAR(out[2 * 2559], kDc * 0.2f * 1.25f, 1e-5);
  EXPECT_NEAR(out[2 * 2560], kDc * 0.8f * 1.25f, 1e-5);
}

TEST(Automation, SeekIntoMidClipAppliesImmediately) {
  Song s;
  const int id = s.automation(chVol(s.ch), {0, 96}, {0.f, 1.f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  s.render(512);
  s.e.seek(12000);
  const auto out = s.render(64);
  // 12000 % 64 = 32: the first tick is 32 frames, the next starts at 12032.
  for (int f = 0; f < 64; ++f) ASSERT_NEAR(out[2 * f], kDc * (f < 32 ? 12000 : 12032) / kFpb * 1.25, 1e-5) << f;
  // Stopped: a seek still applies the value at the new position.
  s.e.stop();
  s.render(64);
  s.e.seek(6000);
  s.render(64);
  EXPECT_NEAR(s.e.automationValue(chVol(s.ch)), 0.25f, 1e-5);
}

TEST(Automation, LoopRegionWraps) {
  Song s;
  const int id = s.automation(chVol(s.ch), {0, 96}, {0.f, 1.f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  ASSERT_EQ(s.e.setLoop(6000, 9000, true), 0);
  s.e.play();
  const int n = 9000 + 3000 + 500;
  const auto out = s.render(n);
  int64_t pos = 0;
  int64_t chunk = 0;
  bool wrapped = false;
  for (int f = 0; f < n; ++f) {
    if (f == 0 || pos % 64 == 0 || (wrapped && pos == 6000)) chunk = pos;  // ticks restart at the loop start
    const double v = double(chunk) / kFpb;
    ASSERT_NEAR(out[2 * f], kDc * v * 1.25, 1e-5) << f << " pos " << pos;
    if (++pos == 9000) {
      pos = 6000;
      wrapped = true;
    }
  }
}

TEST(Automation, OverlapLowestTrackWins) {
  Song s;
  const int t2 = s.e.addTrack();
  const int lo = s.automation(chVol(s.ch), {0}, {0.2f});
  const int hi = s.automation(chVol(s.ch), {0}, {0.8f});
  ASSERT_GT(s.e.addAutomationClip(t2, hi, 0, 96000, 0), 0);
  ASSERT_GT(s.e.addAutomationClip(s.track, lo, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(1024);
  EXPECT_NEAR(out[2 * 1000], kDc * 0.2f * 1.25f, 1e-5);
}

TEST(Automation, ClipEndKeepsLastValueAndMutedClipIgnored) {
  {
    Song s;
    const int id = s.automation(chVol(s.ch), {0}, {0.4f});
    ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 2048, 0), 0);
    s.e.play();
    const auto out = s.render(4096);
    EXPECT_NEAR(out[2 * 4000], kDc * 0.4f * 1.25f, 1e-5);
  }
  {
    Song s;
    const int id = s.automation(chVol(s.ch), {0}, {0.4f});
    const int clip = s.e.addAutomationClip(s.track, id, 0, 96000, 0);
    ASSERT_EQ(s.e.setClipMute(clip, true), 0);
    s.e.play();
    const auto out = s.render(1024);
    EXPECT_NEAR(out[2 * 1000], kDc * 0.78f, 1e-5);
    EXPECT_EQ(s.e.automationValue(chVol(s.ch)), -1.f);
  }
}

TEST(Automation, PatModeIgnoresAutomation) {
  Song s;
  s.e.setSongMode(false);
  const int id = s.automation(chVol(s.ch), {0}, {0.4f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(1024);
  EXPECT_NEAR(out[2 * 1000], kDc * 0.78f, 1e-5);
}

TEST(Automation, InsertVolumeAndPanRespond) {
  Song s;
  ASSERT_EQ(s.e.routeChannel(s.ch, 1), 0);
  const int id = s.automation({musian::kAutoInsertVolume, 1, 0, 0}, {0}, {0.4f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(1024);
  // Ramped over the first control tick, then exact.
  for (int f = 64; f < 1024; ++f) ASSERT_NEAR(out[2 * f], kDc * 0.78f * 0.5f, 1e-5) << f;
}

TEST(Automation, FxParamFilterCutoffResponds) {
  auto level = [](float cutoff) {
    Song s([](int i) { return 0.5f * std::sin(2.0f * 3.14159265f * 8000.f * float(i) / kRate); }, "sine8k.wav");
    EXPECT_EQ(s.e.routeChannel(s.ch, 1), 0);
    EXPECT_EQ(s.e.fxSet(1, 0, 1), 0);
    EXPECT_EQ(s.e.fxParam(1, 0, 1, 0.5f), 0);
    const int id = s.automation({musian::kAutoFxParam, 1, 0, 1}, {0}, {cutoff});
    EXPECT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
    s.e.play();
    return rms(s.render(8192), 8192);  // past the 10 ms parameter smoothing
  };
  const double open = level(1.f), closed = level(0.f);
  EXPECT_GT(open, 0.2);
  EXPECT_LT(closed, open * 0.05);
}

TEST(Automation, SynthParamResponds) {
  auto level = [](float v) {
    Engine e(kRate, nullptr);
    const int ch = e.addSynthChannel();
    const int32_t st = 0, len = 384;
    const uint8_t p = 69;
    const float vel = 0.8f;
    e.setChannelNotesIn(1, ch, &st, &len, &p, &vel, nullptr, 1);
    const int pt = e.addTrack();
    EXPECT_GT(e.addPatternClip(pt, 1, 0, 96000, 0), 0);
    const int t = e.addTrack();
    e.setSongMode(true);
    const int id = e.automationCreate({musian::kAutoSynthParam, ch, musian::synth::kOsc1Level, 0});
    EXPECT_GT(id, 0);
    const float tk = 0;
    EXPECT_EQ(e.automationSetPoints(id, &tk, &v, nullptr, nullptr, 1), 0);
    EXPECT_GT(e.addAutomationClip(t, id, 0, 96000, 0), 0);
    e.play();
    std::vector<float> out(8192 * 2);
    e.renderOffline(out.data(), 8192);
    return rms(out, 4096);
  };
  EXPECT_GT(level(1.f), 0.02);
  EXPECT_LT(level(0.f), 1e-4);
}

TEST(Automation, ChannelPanAndPitchRespond) {
  Song s;
  const int id = s.automation({musian::kAutoChannelPan, s.ch, 0, 0}, {0}, {1.f});  // hard right
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  const int pid = s.automation({musian::kAutoChannelPitch, s.ch, 0, 0}, {0}, {1.f});  // +2 semitones
  ASSERT_GT(s.e.addAutomationClip(s.track, pid, 0, 96000, 0), 0);
  s.e.play();
  const auto out = s.render(1024);
  EXPECT_NEAR(out[2 * 500], 0.f, 1e-5);
  EXPECT_NEAR(out[2 * 500 + 1], kDc * 0.78f * std::sqrt(2.f), 1e-5);
  EXPECT_NEAR(s.e.automationValue({musian::kAutoChannelPitch, s.ch, 0, 0}), 1.f, 1e-6);
}

TEST(Automation, DeleteRemovesItsClips) {
  Song s;
  const int id = s.automation(chVol(s.ch), {0}, {0.4f});
  const int clip = s.e.addAutomationClip(s.track, id, 0, 96000, 0);
  ASSERT_GT(clip, 0);
  ASSERT_EQ(s.e.automationDelete(id), 0);
  EXPECT_EQ(s.e.removeClip(clip), -1);
  EXPECT_EQ(s.e.automationDelete(id), -1);
  s.e.play();
  const auto out = s.render(1024);
  EXPECT_NEAR(out[2 * 1000], kDc * 0.78f, 1e-5);
}

TEST(AutomationApi, CreateSetAddValue) {
  MusianEngine* e = musian_create(kRate);
  ASSERT_NE(e, nullptr);
  EXPECT_EQ(musian_automation_create(e, musian::kAutoInsertVolume, 99, 0, 0), -1);
  const int id = musian_automation_create(e, musian::kAutoInsertVolume, 0, 0, 0);
  ASSERT_GT(id, 0);
  const float t[2] = {0, 96}, v[2] = {0.2f, 0.6f}, ten[2] = {0, 0};
  const int ty[2] = {0, 0};
  EXPECT_EQ(musian_automation_set_points(e, id, t, v, ten, ty, 2), 0);
  const int tr = musian_add_track(e);
  EXPECT_GT(musian_add_automation_clip(e, tr, id, 0, 96000, 0), 0);
  EXPECT_EQ(musian_automation_value(e, musian::kAutoInsertVolume, 0, 0, 0), -1.f);
  EXPECT_EQ(musian_automation_delete(e, id), 0);
  musian_destroy(e);
}

TEST(Automation, FxParamSeekReachesTargetWithinOneTick) {
  Song s;
  ASSERT_EQ(s.e.routeChannel(s.ch, 1), 0);
  ASSERT_EQ(s.e.fxSet(1, 0, 1), 0);
  ASSERT_EQ(s.e.fxParam(1, 0, 1, 0.1f), 0);
  const int id = s.automation({musian::kAutoFxParam, 1, 0, 1}, {0, 96}, {0.f, 1.f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  s.render(512);
  s.e.seek(12032);  // tick-aligned: value 0.5013..
  s.render(64);
  EXPECT_FLOAT_EQ(s.e.fxSmoothedForTest(1, 0, 1), 12032.f / 24000.f);
}

TEST(Automation, FxParamHoldJumpLandsOnTheRightTick) {
  Song s;
  ASSERT_EQ(s.e.routeChannel(s.ch, 1), 0);
  ASSERT_EQ(s.e.fxSet(1, 0, 1), 0);
  const int id = s.automation({musian::kAutoFxParam, 1, 0, 1}, {0, 10, 20}, {0.2f, 0.8f, 0.8f},
                              {musian::kCurveHold, musian::kCurveHold, musian::kCurveSingle});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  s.render(2559);
  EXPECT_FLOAT_EQ(s.e.fxSmoothedForTest(1, 0, 1), 0.2f);
  s.render(1);
  EXPECT_FLOAT_EQ(s.e.fxSmoothedForTest(1, 0, 1), 0.2f);
  s.render(64);  // tick at 2560 (jump at 2500)
  EXPECT_FLOAT_EQ(s.e.fxSmoothedForTest(1, 0, 1), 0.8f);
}

TEST(Automation, PitchOverrideClearedWhenNoAutomationTargetsIt) {
  Song s([](int i) { return 0.5f * float(i) / 48000.f; }, "ramp.wav");
  const int id = s.automation({musian::kAutoChannelPitch, s.ch, 0, 0}, {0}, {1.f});
  ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
  s.e.play();
  const double base = 0.5 / 48000.0 * 0.78;
  auto out = s.render(1024);
  EXPECT_NEAR((out[2 * 600] - out[2 * 500]) / 100.0, base * std::exp2(2.0 / 12.0), base * 1e-3);
  ASSERT_EQ(s.e.automationDelete(id), 0);
  out = s.render(1024);
  EXPECT_NEAR((out[2 * 600] - out[2 * 500]) / 100.0, base, base * 1e-3);
}

TEST(Automation, ResultDoesNotDependOnCallerBlockSize) {
  auto run = [](int block) {
    Song s([](int i) { return 0.5f * std::sin(0.3f * float(i)); }, "sine_bs.wav");
    EXPECT_EQ(s.e.routeChannel(s.ch, 1), 0);
    EXPECT_EQ(s.e.fxSet(1, 0, 1), 0);
    EXPECT_EQ(s.e.fxSet(1, 1, 2), 0);
    const int cut = s.automation({musian::kAutoFxParam, 1, 0, 1}, {0, 8, 20}, {0.9f, 0.2f, 0.7f},
                                 {musian::kCurveHold, musian::kCurveSingle, musian::kCurveSingle});
    EXPECT_GT(s.e.addAutomationClip(s.track, cut, 0, 96000, 0), 0);
    const int fb = s.automation({musian::kAutoFxParam, 1, 1, 1}, {0, 24}, {0.1f, 0.8f});
    EXPECT_GT(s.e.addAutomationClip(s.track, fb, 0, 96000, 0), 0);
    const int id = s.automation(chVol(s.ch), {0, 10, 96}, {0.1f, 0.9f, 0.3f},
                                {musian::kCurveHold, musian::kCurveSingle, musian::kCurveSingle});
    EXPECT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
    s.e.play();
    std::vector<float> all;
    for (int done = 0; done < 6000; done += block) {
      const auto o = s.render(block);
      all.insert(all.end(), o.begin(), o.end());
    }
    return all;
  };
  const auto a = run(6000), b = run(100), c = run(111), d = run(37);
  for (size_t i = 0; i < a.size(); ++i) {
    ASSERT_EQ(a[i], b[i]) << i;
    if (i < c.size()) ASSERT_EQ(a[i], c[i]) << i;
    if (i < d.size()) ASSERT_EQ(a[i], d[i]) << i;
  }
}

TEST(Automation, LoopWrapRampsOverOneTick) {
  // Insert 0 (Master insert) volume: linear 0.2 -> 0.8 over one beat, loop
  // wraps at 0.5 back to 0.2. Gain = output / the same song at unity.
  auto run = [](bool automate) {
    Song s;
    if (automate) {
      const int id = s.automation({musian::kAutoInsertVolume, 0, 0, 0}, {0, 96}, {0.2f, 0.8f});
      EXPECT_GT(s.e.addAutomationClip(s.track, id, 0, 96000, 0), 0);
    } else {
      EXPECT_EQ(s.e.setInsertVolume(0, 1.f), 0);
    }
    EXPECT_EQ(s.e.setLoop(0, 12800, true), 0);  // multiple of 64
    s.e.play();
    return s.render(12800 + 200);
  };
  const auto a = run(true), ref = run(false);
  auto gain = [&](size_t f) { return a[2 * f] / ref[2 * f]; };
  const size_t w = 12800;
  const float before = gain(w - 1), after = gain(w + 64);
  EXPECT_NEAR(before, 0.5f * 1.25f, 0.03f);  // last tick evaluated at 12736
  EXPECT_NEAR(after, 0.2f * 1.25f, 0.01f);
  const float step = before - after;
  EXPECT_LT(before - gain(w), step * 0.1f);                       // no single-sample jump
  EXPECT_NEAR(gain(w + 32), before - step * 0.5f, step * 0.1f);  // linear over the tick
}

// 250 frames are one tick; the clip ends at 5000 = tick 20, off the 64-frame grid.
TEST(Automation, ClipLandsOnItsEndValue) {
  struct Case {
    std::vector<float> ticks, values;
    float end;
    int type;
  };
  const Case cases[] = {
      {{0, 20}, {0.8f, 0.f}, 0.f, musian::kCurveSingle},
      {{0, 20}, {0.8f, 0.f}, 0.f, musian::kCurveHalfSine},
      {{0, 40}, {0.8f, 0.f}, 0.4f, musian::kCurveSingle},          // cut short by the clip's length
      {{0, 20, 20}, {0.2f, 0.7f, 0.f}, 0.7f, musian::kCurveSingle},  // a jump on the end is not taken
      {{0, 20}, {0.3f, 0.9f}, 0.3f, musian::kCurveHold},
  };
  for (const Case& c : cases) {
    SCOPED_TRACE(c.end);
    Song s;
    const int id = s.automation(chVol(s.ch), c.ticks, c.values, std::vector<int>(c.ticks.size(), c.type));
    ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 5000, 0), 0);
    s.e.play();
    const auto out = s.render(8000);
    for (size_t f = 5000; f < 8000; ++f) {
      if (c.end == 0.f) ASSERT_EQ(out[2 * f], 0.f) << f;
      else ASSERT_NEAR(out[2 * f], kDc * c.end * 1.25f, 1e-7f) << f;
    }
    EXPECT_NEAR(s.e.automationValue(chVol(s.ch)), c.end, 1e-6f);
  }
}

TEST(Automation, ClipStartingWhereAnotherEndsWins) {
  for (const bool sameTrack : {true, false}) {
    Song s;
    const int a = s.automation(chVol(s.ch), {0, 20}, {0.8f, 0.f}), b = s.automation(chVol(s.ch), {0}, {0.6f});
    const int first = s.e.addTrack();
    ASSERT_GT(s.e.addAutomationClip(first, a, 0, 5000, 0), 0);
    ASSERT_GT(s.e.addAutomationClip(sameTrack ? first : s.track, b, 5000, 3000, 0), 0);
    s.e.play();
    const auto out = s.render(7000);
    for (size_t f = 5000; f < 7000; ++f) ASSERT_GT(out[2 * f], 0.f) << f;  // never the first clip's 0
    EXPECT_NEAR(out[2 * 5056], kDc * 0.6f * 1.25f, 1e-6f);
  }
  Song s;  // an overlap that goes on is not interrupted either
  const int a = s.automation(chVol(s.ch), {0, 20}, {0.8f, 0.f}), b = s.automation(chVol(s.ch), {0}, {0.6f});
  ASSERT_GT(s.e.addAutomationClip(s.track, a, 0, 5000, 0), 0);
  ASSERT_GT(s.e.addAutomationClip(s.e.addTrack(), b, 1000, 7000, 0), 0);
  s.e.play();
  const auto out = s.render(7000);
  for (size_t f = 5000; f < 7000; ++f) ASSERT_GT(out[2 * f], 0.f) << f;
}

TEST(Automation, ALoopWrapLeavesNothingOfItsEnd) {
  for (const int end : {5000, 4995}) {  // on the loop end, and inside its last control tick
    SCOPED_TRACE(end);
    Song s;
    const int id = s.automation(chVol(s.ch), {0, static_cast<float>(end - 2000) / 250.f}, {0.8f, 0.f});
    ASSERT_GT(s.e.addAutomationClip(s.track, id, 2000, end - 2000, 0), 0);
    ASSERT_EQ(s.e.setLoop(1000, 5000, true), 0);
    s.e.play();
    const auto out = s.render(5000 + 5000);
    EXPECT_GT(out[2 * 4900], 0.f);
    for (size_t f = 5000; f < 5500; ++f) {  // up to it with no step
      ASSERT_GE(out[2 * f], out[2 * f - 2] - 1e-6f) << f;
      ASSERT_LT(out[2 * f] - out[2 * f - 2], 0.004f) << f;
    }
    for (size_t f = 5500; f < 6000; ++f) ASSERT_NEAR(out[2 * f], out[2 * 1000], 1e-6f) << f;  // 1000..2000 as at first
    EXPECT_GT(out[2 * 6100], 0.3f);                                       // the clip plays again
  }
  Song s;  // a clip at the loop start wins over the landing
  const int a = s.automation(chVol(s.ch), {0, 12}, {0.8f, 0.f}), b = s.automation(chVol(s.ch), {0}, {0.6f});
  ASSERT_GT(s.e.addAutomationClip(s.track, a, 2000, 3000, 0), 0);
  ASSERT_GT(s.e.addAutomationClip(s.track, b, 1000, 1000, 0), 0);
  ASSERT_EQ(s.e.setLoop(1000, 5000, true), 0);
  s.e.play();
  const auto out = s.render(5500);
  EXPECT_NEAR(out[2 * 5000], kDc * 0.6f * 1.25f, 1e-6f);
}

// Many targets, clips ending off the grid with gaps, a tempo map with a synced
// LFO: one result for every block size, and the export (tail included) equals it.
TEST(Automation, ClipEndsDoNotDependOnTheBlockSizeAndEqualTheExport) {
  for (const bool map : {false, true}) {
    SCOPED_TRACE(map);
    const auto build = [&](Song& s) {
      EXPECT_EQ(s.e.routeChannel(s.ch, 1), 0);
      EXPECT_EQ(s.e.setInsParam(s.ch, 4, 20, 0.2f), 0);  // pitch LFO, tempo synced
      EXPECT_EQ(s.e.setInsParam(s.ch, 4, 25, 1.f), 0);
      EXPECT_EQ(s.e.setInsParam(s.ch, 4, 21, 0.9f), 0);
      EXPECT_EQ(s.e.fxSet(1, 0, 1), 0);
      if (map) {
        const musian::TempoMap::Point pts[2] = {{0, 100.0, musian::TempoMap::kLinear}, {60, 180.0, musian::TempoMap::kLinear}};
        EXPECT_EQ(s.e.setTempoMap(pts, 2), 0);
      }
      const AutoTarget targets[] = {chVol(s.ch), {musian::kAutoInsertVolume, 1, 0, 0}, {musian::kAutoInsertPan, 1, 0, 0},
                                    {musian::kAutoFxParam, 1, 0, 1}, {musian::kAutoMasterVolume, 0, 0, 0},
                                    {musian::kAutoChannelPitch, s.ch, 0, 0}};
      int k = 0;
      for (const AutoTarget& t : targets) {
        const int id = s.automation(t, {0, 9, 21}, {0.9f, 0.4f, 0.7f});
        EXPECT_GT(s.e.addAutomationClip(s.track, id, 100 + 7 * k, 2511 + 13 * k, 0), 0);
        EXPECT_GT(s.e.addAutomationClip(s.track, id, 6000 + 11 * k, 3017 + 5 * k, 250), 0);
        ++k;
      }
    };
    const auto sine = [](int i) { return 0.5f * std::sin(0.1f * static_cast<float>(i)); };
    std::vector<float> first;
    for (const int block : {4096, 64, 37, 333}) {
      Song s(sine, "sine.wav");
      build(s);
      s.e.play();
      std::vector<float> all;
      while (all.size() < 2 * 100000) {
        const auto o = s.render(block);
        all.insert(all.end(), o.begin(), o.end());
      }
      all.resize(2 * 100000);
      if (first.empty()) first = all;
      for (size_t i = 0; i < all.size(); ++i) ASSERT_EQ(all[i], first[i]) << block << " frame " << i / 2;
    }
    Song s(sine, "sine.wav");
    build(s);
    const fs::path p = processTempDir() / "automation" / "ends.wav";
    ASSERT_EQ(s.e.exportStart(u8(p), 2, 2, 0, 0, false), 0);
    while (s.e.exportState() == musian::ExportJob::kRunning) std::this_thread::sleep_for(std::chrono::milliseconds(2));
    const auto w = wavtest::read(p);
    ASSERT_TRUE(w.ok);
    for (size_t i = 0; i < std::min(first.size(), w.floats.size()); ++i) ASSERT_EQ(w.floats[i], first[i]) << "export, frame " << i / 2;
  }
}

// The send level (kind 15) lands too: post and pre-fader, through a delay. Its
// gain ramps over one control tick.
TEST(Automation, SendLevelClipLandsOnItsEndValue) {
  for (const bool pre : {false, true})
    for (const float delay : {0.f, 20.f})
      for (const float end : {0.f, 0.4f}) {
        SCOPED_TRACE(::testing::Message() << "pre " << pre << ", delay " << delay << ", end " << end);
        Song s;
        ASSERT_EQ(s.e.routeChannel(s.ch, 1), 0);
        ASSERT_EQ(s.e.mixerToMaster(1, false), 0);  // heard through the send only
        ASSERT_EQ(s.e.mixerSend(1, 40, 1.f, false), 0);
        if (pre) {
          ASSERT_EQ(s.e.mixerSendPre(1, 40, true), 0);
          ASSERT_EQ(s.e.setInsertVolume(1, 0.f), 0);
        }
        ASSERT_EQ(s.e.setInsertDelay(1, delay), 0);
        const AutoTarget send{musian::kAutoSendLevel, 1, 40, 0};
        const int id = s.automation(send, {0, 20}, {0.8f, end});
        ASSERT_GT(s.e.addAutomationClip(s.track, id, 0, 5000, 0), 0);
        s.e.play();
        const auto out = s.render(8000);
        ASSERT_GT(out[2 * 4900], 0.01f);
        const float held = out[2 * 5064];
        if (end == 0.f) ASSERT_EQ(held, 0.f);
        else ASSERT_GT(held, 0.01f);
        for (size_t f = 5064; f < 8000; ++f) ASSERT_NEAR(out[2 * f], held, 1e-7f) << f;
        EXPECT_NEAR(s.e.automationValue(send), end, 1e-6f);
      }
}
