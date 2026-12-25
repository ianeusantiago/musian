#include "musian/musian_engine.h"

#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "dr_wav.h"
#include "engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;

class EngineApiTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_engine_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
    ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);  // timeline tests: SONG mode (PAT is the default)
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }

  // Stereo float WAV; sample i = f(i).
  template <class F>
  std::string writeWav(const std::string& name, int64_t frames, F f) {
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i) data[i * 2] = data[i * 2 + 1] = f(i);
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav wav;
    EXPECT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&wav, static_cast<drwav_uint64>(frames), data.data());
    drwav_uninit(&wav);
    return path;
  }
  std::string dcWav(int64_t frames = kRate) {
    return writeWav("dc.wav", frames, [](int64_t) { return 0.5f; });
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(EngineApiTest, OfflineRenderPlaysClip) {
  const int t = musian_add_track(eng_);
  ASSERT_GT(t, 0);
  const int c = musian_load_clip(eng_, t, dcWav().c_str(), 0);
  ASSERT_GT(c, 0);
  EXPECT_EQ(musian_clip_length(eng_, c), kRate);
  musian_play(eng_);
  std::vector<float> out(512 * 2, -9.f);
  musian_render_offline(eng_, out.data(), 512);
  for (float s : out) EXPECT_NEAR(s, 0.5f, 1e-3f);
  EXPECT_EQ(musian_position(eng_), 512);
}

TEST_F(EngineApiTest, StoppedRendersSilence) {
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_load_clip(eng_, t, dcWav().c_str(), 0), 0);
  std::vector<float> out(256 * 2, -9.f);
  musian_render_offline(eng_, out.data(), 256);
  for (float s : out) EXPECT_EQ(s, 0.f);
  musian_play(eng_);
  musian_render_offline(eng_, out.data(), 256);
  musian_stop(eng_);
  musian_render_offline(eng_, out.data(), 256);
  for (float s : out) EXPECT_EQ(s, 0.f);
}

TEST_F(EngineApiTest, LoopRender) {
  const int t = musian_add_track(eng_);
  const std::string p = writeWav("ramp.wav", 4000, [](int64_t i) { return i / 4000.f; });
  ASSERT_GT(musian_load_clip(eng_, t, p.c_str(), 0), 0);
  EXPECT_EQ(musian_set_loop(eng_, 0, 1000, 1), 0);
  musian_play(eng_);
  std::vector<float> out(2000 * 2);
  musian_render_offline(eng_, out.data(), 2000);
  EXPECT_FLOAT_EQ(out[1000 * 2], out[0]);
  EXPECT_FLOAT_EQ(out[1500 * 2], out[500 * 2]);
  EXPECT_NE(out[999 * 2], out[0]);
}

TEST_F(EngineApiTest, SeekStartsRenderAtFrame) {
  const int t = musian_add_track(eng_);
  const std::string p = writeWav("ramp2.wav", 4000, [](int64_t i) { return i / 4000.f; });
  ASSERT_GT(musian_load_clip(eng_, t, p.c_str(), 0), 0);
  EXPECT_EQ(musian_seek(eng_, -1), -1);
  ASSERT_EQ(musian_seek(eng_, 1000), 0);
  musian_play(eng_);
  std::vector<float> out(100 * 2);
  musian_render_offline(eng_, out.data(), 100);
  EXPECT_FLOAT_EQ(out[0], 1000 / 4000.f);
  EXPECT_EQ(musian_position(eng_), 1100);
}

TEST_F(EngineApiTest, InvalidBpmAndLoopRejected) {
  EXPECT_EQ(musian_set_bpm(eng_, 9.0), -1);
  EXPECT_EQ(musian_set_bpm(eng_, 140.0), 0);
  EXPECT_EQ(musian_set_loop(eng_, 100, 50, 1), -1);
}

TEST_F(EngineApiTest, BadFileReturnsNegative) {
  const int t = musian_add_track(eng_);
  EXPECT_EQ(musian_load_clip(eng_, t, (dir_ / "missing.wav").string().c_str(), 0), -1);
  EXPECT_EQ(musian_load_clip(eng_, 9999, dcWav().c_str(), 0), -100);
  EXPECT_EQ(musian_load_clip(eng_, t, dcWav().c_str(), -5), -1);
  EXPECT_LT(musian_move_clip(eng_, 12345, t, 0), 0);
  EXPECT_LT(musian_remove_clip(eng_, 12345), 0);
}

TEST_F(EngineApiTest, PeaksBins) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav().c_str(), 0);
  std::vector<float> mm(200, -9.f);
  ASSERT_EQ(musian_clip_peaks(eng_, c, mm.data(), 100), 100);
  for (int b = 0; b < 100; ++b) {
    EXPECT_LE(mm[b * 2], mm[b * 2 + 1]);
    EXPECT_NEAR(mm[b * 2 + 1], 0.5f, 1e-3f);
  }
  EXPECT_LT(musian_clip_peaks(eng_, 777, mm.data(), 100), 0);
}

TEST_F(EngineApiTest, MasterPeakResets) {
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_load_clip(eng_, t, dcWav().c_str(), 0), 0);
  musian_play(eng_);
  std::vector<float> out(512 * 2);
  musian_render_offline(eng_, out.data(), 512);
  float l = 0, r = 0;
  musian_master_peak(eng_, &l, &r);
  EXPECT_NEAR(l, 0.5f, 1e-3f);
  EXPECT_NEAR(r, 0.5f, 1e-3f);
  musian_master_peak(eng_, &l, &r);
  EXPECT_EQ(l, 0.f);
  EXPECT_EQ(r, 0.f);
}

TEST_F(EngineApiTest, MoveRemoveAndLargeRender) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav().c_str(), 0);
  EXPECT_EQ(musian_move_clip(eng_, c, t, 10000), 0);
  musian_play(eng_);
  std::vector<float> out(12000 * 2);
  musian_render_offline(eng_, out.data(), 12000);  // > 4096: chunked
  EXPECT_EQ(out[9999 * 2], 0.f);
  EXPECT_NEAR(out[10000 * 2], 0.5f, 1e-3f);
  EXPECT_EQ(musian_remove_clip(eng_, c), 0);
  musian_render_offline(eng_, out.data(), 100);
  for (int i = 0; i < 200; ++i) EXPECT_EQ(out[i], 0.f);
}

#ifndef _WIN32  // Windows has a real (WASAPI) device factory
TEST_F(EngineApiTest, NoDeviceOnHost) { EXPECT_EQ(musian_start_device(eng_), -1); }
#endif

TEST_F(EngineApiTest, ConcurrentEditsWhileRendering) {
  const std::string p = dcWav(4800);
  const int t = musian_add_track(eng_);
  musian_play(eng_);
  std::atomic<bool> done{false};
  std::atomic<bool> finite{true};
  std::thread audio([&] {
    std::vector<float> out(256 * 2);
    while (!done.load()) {
      musian_render_offline(eng_, out.data(), 256);
      for (float s : out)
        if (!std::isfinite(s)) finite = false;
    }
  });
  std::thread control([&] {
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
    int last = -1;
    while (std::chrono::steady_clock::now() < end) {
      const int c = musian_load_clip(eng_, t, p.c_str(), 0);
      if (c > 0) musian_move_clip(eng_, c, t, 100);
      if (last > 0) musian_remove_clip(eng_, last);
      musian_set_track_volume(eng_, t, 0.5f);
      last = c;
    }
  });
  control.join();
  done = true;
  audio.join();
  EXPECT_TRUE(finite.load());
}

namespace {
struct FakeDevice : musian::AudioDevice {
  std::function<void(float*, int)>* sink;
  explicit FakeDevice(std::function<void(float*, int)>* s) : sink(s) {}
  bool open(int, std::function<void(float*, int)> cb) override {
    *sink = std::move(cb);
    return true;
  }
  void close() override { *sink = nullptr; }
  int bufferFrames() const override { return 256; }
};

struct DyingDevice : musian::AudioDevice {
  std::atomic<bool>* alive;
  int *opens, *closes;
  DyingDevice(std::atomic<bool>* a, int* o, int* c) : alive(a), opens(o), closes(c) {}
  bool open(int, std::function<void(float*, int)>) override {
    ++*opens;
    *alive = true;
    return true;
  }
  void close() override { ++*closes; }
  int bufferFrames() const override { return 256; }
  bool healthy() const override { return alive->load(); }
};
}  // namespace

TEST(EngineDevice, UnhealthyDeviceIsReportedAndReopened) {
  std::atomic<bool> alive{true};
  int closes = 0, opens = 0;
  musian::Engine eng(kRate, [&] { return std::make_unique<DyingDevice>(&alive, &opens, &closes); });
  EXPECT_FALSE(eng.deviceHealthy());
  ASSERT_EQ(eng.startDevice(), 0);
  EXPECT_TRUE(eng.deviceHealthy());
  ASSERT_EQ(eng.startDevice(), 0);  // healthy: no reopen
  EXPECT_EQ(opens, 1);
  alive = false;  // simulated unplug
  EXPECT_FALSE(eng.deviceHealthy());
  ASSERT_EQ(eng.startDevice(), 0);
  EXPECT_EQ(closes, 1);
  EXPECT_EQ(opens, 2);
  EXPECT_TRUE(eng.deviceHealthy());
  EXPECT_TRUE(eng.deviceRunning());
  eng.stopDevice();
  EXPECT_FALSE(eng.deviceHealthy());
}

TEST(EngineDevice, OfflineRenderIsNoOpWhileDeviceRuns) {
  std::function<void(float*, int)> cb;
  musian::Engine eng(kRate, [&] { return std::make_unique<FakeDevice>(&cb); });
  eng.addTrack();
  eng.play();
  ASSERT_EQ(eng.startDevice(), 0);
  EXPECT_TRUE(eng.deviceRunning());
  std::vector<float> out(64 * 2, -9.f);
  eng.renderOffline(out.data(), 64);
  for (float s : out) EXPECT_EQ(s, 0.f);
  EXPECT_EQ(eng.position(), 0);  // offline did not consume transport
  cb(out.data(), 64);            // device callback still renders
  EXPECT_EQ(eng.position(), 64);
  eng.stopDevice();
  EXPECT_FALSE(eng.deviceRunning());
  eng.renderOffline(out.data(), 64);
  EXPECT_EQ(eng.position(), 128);
}

TEST(EngineApi, DeviceHealthyNullAndStopped) {
  EXPECT_EQ(musian_device_healthy(nullptr), 0);
  MusianEngine* e = musian_create(kRate);
  EXPECT_EQ(musian_device_healthy(e), 0);  // no device opened
  musian_destroy(e);
}

TEST_F(EngineApiTest, BpmRange) {
  EXPECT_EQ(musian_set_bpm(eng_, 9.9), -1);
  EXPECT_EQ(musian_set_bpm(eng_, 523.0), -1);
  EXPECT_EQ(musian_set_bpm(eng_, 10.0), 0);
  EXPECT_EQ(musian_set_bpm(eng_, 522.0), 0);
}

TEST_F(EngineApiTest, ClipRegionRejectsInvalid) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav(1000).c_str(), 0);
  ASSERT_GT(c, 0);
  EXPECT_EQ(musian_set_clip_region(eng_, c, 0, 0), -1);
  EXPECT_EQ(musian_set_clip_region(eng_, c, -1, 10), -1);
  EXPECT_EQ(musian_set_clip_region(eng_, c, 500, 501), -1);
  EXPECT_EQ(musian_set_clip_region(eng_, 999, 0, 10), -1);
  EXPECT_EQ(musian_set_clip_region(eng_, c, 500, 500), 0);
  EXPECT_EQ(musian_clip_length(eng_, c), 500);
  EXPECT_EQ(musian_set_clip_gain(eng_, c, 4.5f), -1);
  EXPECT_EQ(musian_set_clip_gain(eng_, c, -0.1f), -1);
  EXPECT_EQ(musian_set_clip_gain(eng_, c, 4.f), 0);
  EXPECT_EQ(musian_set_clip_gain(eng_, 999, 1.f), -1);
  EXPECT_EQ(musian_set_clip_mute(eng_, 999, 1), -1);
}

TEST_F(EngineApiTest, ClipRegionPlaysSubrange) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t,
      writeWav("ramp.wav", 1000, [](int64_t i) { return static_cast<float>(i) / 1000.f; }).c_str(), 100);
  ASSERT_GT(c, 0);
  ASSERT_EQ(musian_set_clip_region(eng_, c, 200, 300), 0);
  musian_play(eng_);
  std::vector<float> out(600 * 2, -9.f);
  musian_render_offline(eng_, out.data(), 600);
  // Pan law at center is unity; clip starts at timeline 100, plays buffer 200..499.
  EXPECT_NEAR(out[99 * 2], 0.f, 1e-6f);
  EXPECT_NEAR(out[100 * 2], 0.2f, 1e-3f);
  EXPECT_NEAR(out[399 * 2], 0.499f, 1e-3f);
  EXPECT_NEAR(out[400 * 2], 0.f, 1e-6f);
}

TEST_F(EngineApiTest, ClipGainScales) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav().c_str(), 0);
  ASSERT_EQ(musian_set_clip_gain(eng_, c, 0.5f), 0);
  musian_play(eng_);
  std::vector<float> out(64 * 2);
  musian_render_offline(eng_, out.data(), 64);
  EXPECT_NEAR(out[0], 0.25f, 1e-3f);
}

TEST_F(EngineApiTest, ClipMuteSilences) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav().c_str(), 0);
  ASSERT_EQ(musian_set_clip_mute(eng_, c, 1), 0);
  musian_play(eng_);
  std::vector<float> out(64 * 2, -9.f);
  musian_render_offline(eng_, out.data(), 64);
  for (float s : out) EXPECT_EQ(s, 0.f);
  musian_stop(eng_);
  ASSERT_EQ(musian_set_clip_mute(eng_, c, 0), 0);
  musian_play(eng_);
  musian_render_offline(eng_, out.data(), 64);
  EXPECT_NEAR(out[0], 0.5f, 1e-3f);
}

TEST_F(EngineApiTest, DuplicateSharesBuffer) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t,
      writeWav("ramp2.wav", 1000, [](int64_t i) { return static_cast<float>(i) / 2000.f; }).c_str(), 0);
  ASSERT_GT(c, 0);
  const int d = musian_duplicate_clip(eng_, c, t, 2000);
  ASSERT_GT(d, 0);
  EXPECT_NE(d, c);
  EXPECT_EQ(musian_clip_length(eng_, d), 1000);
  EXPECT_EQ(musian_duplicate_clip(eng_, 999, t, 0), -1);
  EXPECT_EQ(musian_duplicate_clip(eng_, c, t, -1), -1);
  EXPECT_EQ(musian_duplicate_clip(eng_, c, 999, 0), -100);
  musian_play(eng_);
  std::vector<float> out(3000 * 2);
  musian_render_offline(eng_, out.data(), 3000);
  for (int i = 0; i < 1000; ++i) {
    ASSERT_FLOAT_EQ(out[(2000 + i) * 2], out[i * 2]) << i;
    ASSERT_FLOAT_EQ(out[(2000 + i) * 2 + 1], out[i * 2 + 1]) << i;
  }
}

TEST_F(EngineApiTest, StretchCApi) {
  const int t = musian_add_track(eng_);
  const int c = musian_load_clip(eng_, t, dcWav(kRate).c_str(), 0);
  ASSERT_GT(c, 0);
  EXPECT_EQ(musian_set_original_bpm(eng_, c, 0, 1.0), -1);
  EXPECT_EQ(musian_set_original_bpm(eng_, 777, 1, 100.0), -100);
  EXPECT_EQ(musian_set_stretch_enabled(eng_, 0), 0);
  EXPECT_EQ(musian_set_original_bpm(eng_, c, 0, 60.0), 0);
  EXPECT_EQ(musian_clip_length(eng_, c), kRate);
  EXPECT_EQ(musian_set_stretch_enabled(eng_, 1), 0);
  for (int i = 0; i < 400 && musian_stretch_generation(eng_) == 0; ++i)
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
  EXPECT_GT(musian_stretch_generation(eng_), 0);
  EXPECT_NEAR(static_cast<double>(musian_clip_length(eng_, c)), kRate / 2.0, kRate * 0.01);
  int64_t off = -1, len = -1, buf = -1;
  EXPECT_EQ(musian_clip_region(eng_, c, &off, &len, &buf), 0);
  EXPECT_EQ(off, 0);
  EXPECT_EQ(len, buf);
  EXPECT_EQ(musian_clip_region(eng_, 999, &off, &len, &buf), -1);
  EXPECT_EQ(musian_set_stretch_enabled(nullptr, 1), -1);
  EXPECT_EQ(musian_stretch_generation(nullptr), 0);
}

TEST_F(EngineApiTest, FxApiBadArgs) {
  EXPECT_EQ(musian_fx_param_count(0), 0);
  EXPECT_EQ(musian_fx_param_count(1), 3);
  EXPECT_EQ(musian_fx_param_count(6), 3);
  EXPECT_EQ(musian_fx_param_count(17), -1);
  EXPECT_EQ(musian_fx_set(nullptr, 1, 0, 1), -1);
  EXPECT_EQ(musian_fx_set(eng_, 65, 0, 1), -1);
  EXPECT_EQ(musian_fx_set(eng_, 1, 10, 1), -1);
  EXPECT_EQ(musian_fx_set(eng_, 1, 0, 17), -1);
  EXPECT_EQ(musian_fx_param(eng_, 1, 0, 0, 0.5f), -1);
  EXPECT_EQ(musian_fx_set(eng_, 0, 0, 5), 0);
  EXPECT_EQ(musian_fx_param(eng_, 0, 0, 2, 0.5f), -1);
  EXPECT_EQ(musian_fx_param(eng_, 0, 0, 1, 2.f), -1);
  EXPECT_EQ(musian_fx_param(eng_, 0, 0, 1, 0.5f), 0);
  EXPECT_EQ(musian_fx_mix(eng_, 0, 0, 1.5f), -1);
  EXPECT_EQ(musian_fx_mix(nullptr, 0, 0, 0.5f), -1);
  EXPECT_EQ(musian_fx_mix(eng_, 0, 0, 0.5f), 0);
  EXPECT_EQ(musian_fx_enable(eng_, 0, -1, 1), -1);
  EXPECT_EQ(musian_fx_enable(eng_, 0, 0, 0), 0);
  EXPECT_EQ(musian_fx_slots_enable(eng_, -1, 1), -1);
  EXPECT_EQ(musian_fx_slots_enable(eng_, 0, 1), 0);
  EXPECT_EQ(musian_fx_move(eng_, 0, 0, 10), -1);
  EXPECT_EQ(musian_fx_move(eng_, 0, 0, 3), 0);
  EXPECT_EQ(musian_fx_set(eng_, 0, 3, 0), 0);
  std::vector<float> out(512 * 2);
  musian_render_offline(eng_, out.data(), 512);
}

TEST_F(EngineApiTest, SynthChannelStepPlaysC5) {
  ASSERT_EQ(musian_set_song_mode(eng_, 0), 0);
  const int ch = musian_add_synth_channel(eng_);
  ASSERT_GT(ch, 0);
  ASSERT_EQ(musian_synth_param(eng_, ch, 0, 0.f), 0);  // osc1 Seno
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(musian_route_channel(eng_, ch, 3), 0);
  musian_play(eng_);
  std::vector<float> out(6000 * 2);
  for (int f = 0; f < 6000; f += 500) musian_render_offline(eng_, out.data() + f * 2, 500);
  int crossings = 0;
  double first = -1, last = -1;
  for (int f = 241; f < 5800; ++f) {
    const float p = out[(f - 1) * 2], q = out[f * 2];
    if (p < 0.f && q >= 0.f) {
      const double t = f - 1 + p / (p - q);
      if (first < 0) first = t;
      last = t;
      ++crossings;
    }
  }
  ASSERT_GT(crossings, 2);
  EXPECT_NEAR((crossings - 1) * kRate / (last - first), 523.25, 1.0);
  ASSERT_EQ(musian_set_channel_mute(eng_, ch, 1), 0);
  musian_render_offline(eng_, out.data(), 2000);
  musian_render_offline(eng_, out.data(), 1000);
  float m = 0;
  for (int i = 0; i < 2000; ++i) m = std::max(m, std::fabs(out[static_cast<size_t>(i)]));
  EXPECT_LT(m, 1e-5f);
  EXPECT_EQ(musian_remove_channel(eng_, ch), 0);
  musian_render_offline(eng_, out.data(), 1000);
}

TEST_F(EngineApiTest, SynthParamBadArgs) {
  EXPECT_EQ(musian_synth_param_count(), 43);
  EXPECT_EQ(musian_add_synth_channel(nullptr), -1);
  const int ch = musian_add_synth_channel(eng_);
  ASSERT_GT(ch, 0);
  EXPECT_EQ(musian_synth_param(nullptr, ch, 0, 0.5f), -1);
  EXPECT_EQ(musian_synth_param(eng_, ch, -1, 0.5f), -1);
  EXPECT_EQ(musian_synth_param(eng_, ch, 43, 0.5f), -1);
  EXPECT_EQ(musian_synth_param(eng_, ch, 0, 1.01f), -1);
  EXPECT_EQ(musian_synth_param(eng_, ch, 0, std::nanf("")), -1);
  EXPECT_EQ(musian_synth_param(eng_, ch + 50, 0, 0.5f), -100);
  const int smp = musian_add_channel(eng_, dcWav(100).c_str());
  ASSERT_GT(smp, 0);
  EXPECT_EQ(musian_synth_param(eng_, smp, 0, 0.5f), -1);  // sampler channel
  EXPECT_EQ(musian_synth_param(eng_, ch, 42, 1.f), 0);
  for (int i = 0; i < 5000; ++i) ASSERT_EQ(musian_synth_param(eng_, ch, 1, (i % 100) / 100.f), 0);  // queue overflow ok
  std::vector<float> out(1024);
  musian_render_offline(eng_, out.data(), 512);
}

#include "core/sequencer.h"

// 120 BPM @ 48 kHz: fpb 24000, step 6000, 16-step pattern 96000 frames.
TEST(PatternClipEvents, OffsetLoopAndCut) {
  musian::Pattern p;
  p.length = 4;  // 24000 frames
  musian::PatternChannel d;
  d.channel = 7;
  d.steps[0] = d.steps[2] = 1;
  d.notes.push_back({0, 96, 60, 1.f, false});  // one beat = whole pattern
  p.channels.push_back(d);
  musian::Clip c;
  c.pattern = 1;
  c.start = 1000;
  c.offset = 12000;   // starts at step 2
  c.length = 40000;   // loops once and is cut at 41000
  struct Ev { int ch; int64_t t; int64_t len; bool step; };
  std::vector<Ev> ev;
  auto collect = [&](int64_t t0, int64_t len) {
    musian::forEachClipEvent(c, p, 0.f, 24000.0, t0, len, [&](int ch, int64_t t, int, float, int64_t lf, bool st) {
      ev.push_back({ch, t, lf, st});
    });
  };
  for (int64_t t = 0; t < 60000; t += 509) collect(t, 509);  // block-split must not change events
  // Steps: step 2 at 1000, step 0 at 13000, step 2 at 25000, step 0 at 37000.
  // Note (pattern-local 0): at 13000 (24000 long) and 37000 (cut to 4000).
  std::vector<int64_t> steps, notes, noteLens;
  for (const Ev& e : ev) {
    EXPECT_EQ(e.ch, 7);
    if (e.step) steps.push_back(e.t);
    else { notes.push_back(e.t); noteLens.push_back(e.len); }
  }
  EXPECT_EQ(steps, (std::vector<int64_t>{1000, 13000, 25000, 37000}));
  EXPECT_EQ(notes, (std::vector<int64_t>{13000, 37000}));
  EXPECT_EQ(noteLens, (std::vector<int64_t>{24000, 4000}));
}

TEST(PatternSharing, StepEditCopiesOnlyThatPattern) {
  musian::Engine eng(kRate, nullptr);
  std::vector<int> ids{1};
  for (int i = 0; i < 200; ++i) ids.push_back(eng.createPattern());
  const int ch = eng.addSynthChannel();
  ASSERT_GT(ch, 0);
  std::vector<const musian::Pattern*> before;
  for (int id : ids) before.push_back(eng.patternForTest(id));
  ASSERT_EQ(eng.setStepIn(ids[5], ch, 3, true), 0);
  ASSERT_EQ(eng.selectPattern(ids[7]), 0);
  ASSERT_EQ(eng.setSwing(0.5f), 0);
  for (size_t i = 0; i < ids.size(); ++i) {
    if (i == 5) EXPECT_NE(eng.patternForTest(ids[i]), before[i]);
    else EXPECT_EQ(eng.patternForTest(ids[i]), before[i]) << i;
  }
  EXPECT_EQ(eng.patternForTest(ids[5])->channels.at(0).steps[3], 1);
}

TEST_F(EngineApiTest, SetChannelSampleReplacesKeepingId) {
  const std::string loud = writeWav("loud.wav", 4800, [](int64_t) { return 0.5f; });
  const std::string soft = writeWav("soft.wav", 4800, [](int64_t) { return 0.25f; });
  const int ch = musian_add_channel(eng_, loud.c_str());
  ASSERT_GT(ch, 0);
  EXPECT_EQ(musian_set_channel_sample(nullptr, ch, soft.c_str()), -1);
  EXPECT_EQ(musian_set_channel_sample(eng_, ch, nullptr), -1);
  EXPECT_EQ(musian_set_channel_sample(eng_, ch + 99, soft.c_str()), -100);
  EXPECT_EQ(musian_set_channel_sample(eng_, ch, "nope_missing.wav"), -1);
  const int syn = musian_add_synth_channel(eng_);
  EXPECT_EQ(musian_set_channel_sample(eng_, syn, soft.c_str()), -1);
  auto peakOfPreview = [&] {
    EXPECT_EQ(musian_preview_channel(eng_, ch), 0);
    std::vector<float> out(2 * 1024);
    float peak = 0;
    for (int b = 0; b < 2; ++b) {
      musian_render_offline(eng_, out.data(), 1024);
      for (float x : out) peak = std::max(peak, std::fabs(x));
    }
    for (int b = 0; b < 8; ++b) musian_render_offline(eng_, out.data(), 1024);  // let it end
    return peak;
  };
  const float before = peakOfPreview();
  ASSERT_GT(before, 0.01f);
  EXPECT_EQ(musian_set_channel_sample(eng_, ch, soft.c_str()), 0);
  const float after = peakOfPreview();  // same id, new (half-level) buffer
  EXPECT_NEAR(after / before, 0.5f, 0.02f);
  EXPECT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
}
