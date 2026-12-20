#include "core/tempo_map.h"

#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include "dr_wav.h"
#include "wav_test_util.h"

#include "musian/musian_engine.h"

namespace {

constexpr int kRate = 48000;
using musian::TempoMap;
using musian::TimeSigMap;

// Analytic seconds for a linear ramp b0 -> b1 over T ticks, evaluated at tick t.
double rampSeconds(double b0, double b1, double T, double t) {
  const double bt = b0 + (b1 - b0) * t / T;
  return 60.0 / 96.0 * T / (b1 - b0) * std::log(bt / b0);
}

TEST(TempoMap, ConstantDefault) {
  TempoMap m(kRate, 120.0);
  EXPECT_DOUBLE_EQ(m.tickToFrame(96), 24000.0);  // one beat at 120 BPM
  EXPECT_DOUBLE_EQ(m.frameToTick(48000.0), 192.0);
  EXPECT_DOUBLE_EQ(m.bpmAtTick(1e6), 120.0);
}

TEST(TempoMap, RampIntegration) {
  // 120 -> 60 over 4 bars (16 beats = 1536 ticks), then constant 60.
  TempoMap m(kRate, 120.0, {{0, 120.0, TempoMap::kLinear}, {1536, 60.0, TempoMap::kLinear}});
  const double endS = rampSeconds(120, 60, 1536, 1536);
  EXPECT_NEAR(m.tickToFrame(1536), endS * kRate, 1.0);
  EXPECT_NEAR(m.tickToFrame(768), rampSeconds(120, 60, 1536, 768) * kRate, 1.0);
  // Bar 5 is the ramp end; one more beat at 60 BPM = 1 s.
  EXPECT_NEAR(m.tickToFrame(1632), (endS + 1.0) * kRate, 1.0);
  EXPECT_DOUBLE_EQ(m.bpmAtTick(768), 90.0);
  for (double t : {0.0, 100.0, 768.0, 1535.0, 1536.0, 2000.0})
    EXPECT_NEAR(m.frameToTick(m.tickToFrame(t)), t, 1e-6) << t;
}

TEST(TempoMap, StepChange) {
  TempoMap m(kRate, 120.0, {{0, 120.0, TempoMap::kStep}, {384, 60.0, TempoMap::kStep}});
  EXPECT_DOUBLE_EQ(m.tickToFrame(384), 4 * 24000.0);
  EXPECT_DOUBLE_EQ(m.tickToFrame(480), 4 * 24000.0 + 48000.0);
  EXPECT_DOUBLE_EQ(m.bpmAtTick(383), 120.0);
  EXPECT_DOUBLE_EQ(m.bpmAtTick(384), 60.0);
}

TEST(TempoMap, FirstPointAfterZeroHoldsItsTempo) {
  TempoMap m(kRate, 120.0, {{96, 60.0, TempoMap::kStep}});
  EXPECT_DOUBLE_EQ(m.tickToFrame(96), 48000.0);
}

TEST(TimeSigMap, BarsAndBeats) {
  TimeSigMap s({{0, 7, 8}, {336, 4, 4}});  // one 7/8 bar (7 * 48 ticks), then 4/4
  EXPECT_EQ(s.barAtTick(0), 0);
  EXPECT_EQ(s.barAtTick(335), 0);
  EXPECT_EQ(s.barAtTick(336), 1);
  EXPECT_EQ(s.barAtTick(336 + 384), 2);
  EXPECT_EQ(s.barStartTick(2), 336 + 384);
  TimeSigMap d;
  EXPECT_TRUE(d.isDefault());
  EXPECT_EQ(d.barAtTick(384 * 3), 3);
}

struct TempoApi : ::testing::Test {
  void SetUp() override {
    e_ = musian_create(kRate);
    ASSERT_NE(e_, nullptr);
    musian_set_song_mode(e_, 1);
  }
  void TearDown() override { musian_destroy(e_); }
  std::vector<float> render(int frames, int block = 0) {
    std::vector<float> out(static_cast<size_t>(frames) * 2, 0.f);
    if (block <= 0) {
      musian_render_offline(e_, out.data(), frames);
    } else {
      for (int f = 0; f < frames; f += block)
        musian_render_offline(e_, out.data() + static_cast<size_t>(f) * 2, std::min(block, frames - f));
    }
    return out;
  }
  // (start frame, zero crossings in the first 96 frames) of each click.
  static std::vector<std::pair<int, int>> clicks(const std::vector<float>& o) {
    std::vector<std::pair<int, int>> r;
    const int n = static_cast<int>(o.size() / 2);
    int quiet = 1000;
    for (int f = 0; f < n; ++f) {
      if (std::fabs(o[static_cast<size_t>(f) * 2]) > 1e-7f) {
        if (quiet >= 200) {
          int x = 0;
          for (int g = f + 1; g < std::min(n, f + 96); ++g)
            if ((o[static_cast<size_t>(g - 1) * 2] < 0.f) != (o[static_cast<size_t>(g) * 2] < 0.f)) ++x;
          r.emplace_back(f, x);
        }
        quiet = 0;
      } else {
        ++quiet;
      }
    }
    return r;
  }
  MusianEngine* e_ = nullptr;
};

TEST_F(TempoApi, Validation) {
  MusianTempoPoint ok[2] = {{0, 120.0, 0}, {384, 60.0, 0}};
  EXPECT_EQ(musian_set_tempo_map(e_, ok, 2), 0);
  EXPECT_EQ(musian_set_tempo_map(e_, nullptr, 0), 0);
  MusianTempoPoint lo[1] = {{0, 9.0, 0}};
  EXPECT_EQ(musian_set_tempo_map(e_, lo, 1), -1);
  MusianTempoPoint hi[1] = {{0, 523.0, 0}};
  EXPECT_EQ(musian_set_tempo_map(e_, hi, 1), -1);
  MusianTempoPoint unsorted[2] = {{384, 120.0, 0}, {0, 60.0, 0}};
  EXPECT_EQ(musian_set_tempo_map(e_, unsorted, 2), -1);
  MusianTempoPoint badCurve[1] = {{0, 120.0, 2}};
  EXPECT_EQ(musian_set_tempo_map(e_, badCurve, 1), -1);
  EXPECT_EQ(musian_set_tempo_map(e_, nullptr, 1), -1);
  MusianTimeSig sig[2] = {{0, 7, 8}, {336, 4, 4}};
  EXPECT_EQ(musian_set_time_signatures(e_, sig, 2), 0);
  MusianTimeSig badDen[1] = {{0, 4, 3}};
  EXPECT_EQ(musian_set_time_signatures(e_, badDen, 1), -1);
  MusianTimeSig badNum[1] = {{0, 0, 4}};
  EXPECT_EQ(musian_set_time_signatures(e_, badNum, 1), -1);
  MusianTimeSig unsortedSig[2] = {{384, 3, 4}, {0, 4, 4}};
  EXPECT_EQ(musian_set_time_signatures(e_, unsortedSig, 2), -1);
  EXPECT_EQ(musian_set_loop_region(e_, 0, 0), 0);
  EXPECT_EQ(musian_set_loop_region(e_, 384, 96), -1);
  EXPECT_EQ(musian_set_loop_region(e_, -1, 96), -1);
}

TEST_F(TempoApi, ConversionsFollowMap) {
  EXPECT_EQ(musian_tick_to_frame(e_, 96), 24000);  // default 120 BPM
  MusianTempoPoint ramp[2] = {{0, 120.0, 0}, {1536, 60.0, 0}};
  ASSERT_EQ(musian_set_tempo_map(e_, ramp, 2), 0);
  const double endS = rampSeconds(120, 60, 1536, 1536);
  EXPECT_NEAR(static_cast<double>(musian_tick_to_frame(e_, 1632)), (endS + 1.0) * kRate, 1.0);
  EXPECT_NEAR(musian_frame_to_tick(e_, musian_tick_to_frame(e_, 1000)), 1000.0, 0.01);
  MusianTimeSig sig[2] = {{0, 7, 8}, {336, 4, 4}};
  ASSERT_EQ(musian_set_time_signatures(e_, sig, 2), 0);
  EXPECT_EQ(musian_bar_at_tick(e_, 336), 1);
  EXPECT_EQ(musian_bar_at_tick(e_, 335), 0);
}

TEST_F(TempoApi, DefaultMetronomeUnchanged) {
  // No map + explicit 4/4 behaves as before: beats every 24000 frames at 120.
  MusianTimeSig sig[1] = {{0, 4, 4}};
  ASSERT_EQ(musian_set_time_signatures(e_, sig, 1), 0);
  ASSERT_EQ(musian_set_metronome(e_, 1), 0);
  musian_play(e_);
  const auto c = clicks(render(2 * kRate));
  ASSERT_EQ(c.size(), 4u);
  for (int i = 0; i < 4; ++i) EXPECT_EQ(c[static_cast<size_t>(i)].first, i * 24000);
}

TEST_F(TempoApi, MetronomeAccentsFollowSignatures) {
  // 7/8 bar (7 eighth clicks of 12000 frames at 120), then 4/4 quarters.
  MusianTimeSig sig[2] = {{0, 7, 8}, {336, 4, 4}};
  ASSERT_EQ(musian_set_time_signatures(e_, sig, 2), 0);
  ASSERT_EQ(musian_set_metronome(e_, 1), 0);
  musian_play(e_);
  const auto c = clicks(render(84000 + 4 * 24000 + 100));
  ASSERT_EQ(c.size(), 7u + 4u + 1u);
  for (int i = 0; i < 7; ++i) EXPECT_EQ(c[static_cast<size_t>(i)].first, i * 12000) << i;
  for (int i = 0; i < 5; ++i) EXPECT_EQ(c[static_cast<size_t>(7 + i)].first, 84000 + i * 24000) << i;
  const int accent = c[0].second;
  const int normal = c[1].second;
  EXPECT_GT(accent, normal);  // 1500 Hz vs 1000 Hz
  EXPECT_EQ(c[7].second, accent);
  EXPECT_EQ(c[8].second, normal);
  EXPECT_EQ(c[11].second, accent);
}

TEST_F(TempoApi, MetronomeThroughRampBlockSizeIndependent) {
  MusianTempoPoint ramp[2] = {{0, 120.0, 0}, {1536, 60.0, 0}};
  ASSERT_EQ(musian_set_tempo_map(e_, ramp, 2), 0);
  ASSERT_EQ(musian_set_metronome(e_, 1), 0);
  musian_play(e_);
  const int frames = static_cast<int>(rampSeconds(120, 60, 1536, 1536) * kRate) + kRate + 200;
  const auto a = render(frames);
  musian_stop(e_);
  musian_seek(e_, 0);
  musian_play(e_);
  const auto b = render(frames, 333);
  EXPECT_EQ(a, b);
  const auto c = clicks(a);
  ASSERT_EQ(c.size(), 18u);  // 16 ramp beats + bar 5 + one at 60
  for (int i = 0; i < 18; ++i) {
    const double t = 96.0 * i;
    const double s = t <= 1536 ? rampSeconds(120, 60, 1536, t) : rampSeconds(120, 60, 1536, 1536) + (t - 1536) / 96.0;
    EXPECT_NEAR(c[static_cast<size_t>(i)].first, s * kRate, 1.0) << i;
  }
}

TEST_F(TempoApi, SeekIntoRampLandsOnBeat) {
  MusianTempoPoint ramp[2] = {{0, 120.0, 0}, {1536, 60.0, 0}};
  ASSERT_EQ(musian_set_tempo_map(e_, ramp, 2), 0);
  ASSERT_EQ(musian_set_metronome(e_, 1), 0);
  const int64_t beat9 = musian_tick_to_frame(e_, 96 * 9);
  ASSERT_EQ(musian_seek(e_, beat9 - 100), 0);
  musian_play(e_);
  const auto c = clicks(render(2000));
  ASSERT_GE(c.size(), 1u);
  EXPECT_EQ(c[0].first, 100);
}

TEST_F(TempoApi, LoopRegionWraps) {
  ASSERT_EQ(musian_set_loop_region(e_, 0, 96), 0);  // one beat = 24000 frames at 120
  ASSERT_EQ(musian_set_metronome(e_, 1), 0);
  musian_play(e_);
  const auto c = clicks(render(3 * 24000));
  ASSERT_EQ(c.size(), 3u);
  for (int i = 0; i < 3; ++i) EXPECT_EQ(c[static_cast<size_t>(i)].first, i * 24000);
  EXPECT_LE(musian_position(e_), 24000);
  ASSERT_EQ(musian_set_loop_region(e_, 0, 0), 0);  // none
  render(48000);
  EXPECT_GE(musian_position(e_), 48000);
}

TEST_F(TempoApi, LoopRegionFollowsTempoMap) {
  MusianTempoPoint slow[1] = {{0, 60.0, 1}};
  ASSERT_EQ(musian_set_tempo_map(e_, slow, 1), 0);
  ASSERT_EQ(musian_set_loop_region(e_, 0, 96), 0);  // one beat = 48000 frames at 60
  musian_play(e_);
  render(48000 + 1000);
  EXPECT_EQ(musian_position(e_), 1000);
}


// ---- Sequencing through the map (plan 22 rulings). DC 100-frame sample.
namespace fs = std::filesystem;
struct TempoSeq : ::testing::Test {
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_tempo_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    e_ = musian_create(kRate);
    ASSERT_NE(e_, nullptr);
    std::vector<float> data(200, 0.5f);
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / "dc.wav").string();
    drwav wav;
    ASSERT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&wav, 100, data.data());
    drwav_uninit(&wav);
    ch_ = musian_add_channel(e_, path.c_str());
    ASSERT_GT(ch_, 0);
  }
  void TearDown() override {
    musian_destroy(e_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  void notes(const std::vector<int32_t>& starts) {
    std::vector<int32_t> l(starts.size(), 24);
    std::vector<uint8_t> p(starts.size(), 72);
    std::vector<float> v(starts.size(), 1.f);
    ASSERT_EQ(musian_set_channel_notes(e_, ch_, starts.data(), l.data(), p.data(), v.data(), nullptr,
                                       static_cast<int>(starts.size())),
              0);
  }
  std::vector<float> render(int frames, int block = 0) {
    std::vector<float> out(static_cast<size_t>(frames) * 2, 0.f);
    const int b = block > 0 ? block : frames;
    for (int f = 0; f < frames; f += b)
      musian_render_offline(e_, out.data() + static_cast<size_t>(f) * 2, std::min(b, frames - f));
    return out;
  }
  static std::vector<int64_t> onsets(const std::vector<float>& out) {
    std::vector<int64_t> r;
    const int64_t n = static_cast<int64_t>(out.size() / 2);
    for (int64_t f = 0; f < n; ++f)
      if (out[f * 2] != 0.f && (f == 0 || out[(f - 1) * 2] == 0.f)) r.push_back(f);
    return r;
  }
  std::vector<float> exportWav(int range) {
    const std::string path = (dir_ / "x.wav").string();
    EXPECT_EQ(musian_export_start(e_, path.c_str(), 2, 2, range, 1, 0), 0);
    for (int i = 0; i < 30000 && musian_export_state(e_) == 1; ++i)
      std::this_thread::sleep_for(std::chrono::milliseconds(2));
    EXPECT_EQ(musian_export_state(e_), 2);
    return wavtest::read(dir_ / "x.wav").floats;
  }
  void restart() {
    musian_stop(e_);
    musian_seek(e_, 0);
    musian_play(e_);
  }
  fs::path dir_;
  MusianEngine* e_ = nullptr;
  int ch_ = 0;
};

double rampFrame(double t) {
  const double s = t <= 1536 ? rampSeconds(120, 60, 1536, t) : rampSeconds(120, 60, 1536, 1536) + (t - 1536) / 96.0;
  return s * kRate;
}

TEST_F(TempoSeq, RampNoteAtBar5SongClip) {
  ASSERT_EQ(musian_pattern_set_length(e_, 1, 80), 0);  // 5 bars
  notes({0, 768, 1536});
  MusianTempoPoint ramp[2] = {{0, 120.0, 0}, {1536, 60.0, 0}};
  ASSERT_EQ(musian_set_tempo_map(e_, ramp, 2), 0);
  const int t = musian_add_track(e_);
  // The clip covers the 5 bars at their real (mapped) length; offset nominal 0.
  const int64_t end = musian_tick_to_frame(e_, 1920);
  ASSERT_GT(musian_add_pattern_clip(e_, t, 1, 0, end, 0), 0);
  musian_set_song_mode(e_, 1);
  musian_play(e_);
  const int frames = static_cast<int>(end);
  const auto a = render(frames);
  const auto on = onsets(a);
  ASSERT_EQ(on.size(), 3u);
  EXPECT_EQ(on[0], 0);
  EXPECT_NEAR(static_cast<double>(on[1]), rampFrame(768), 1.0);
  EXPECT_NEAR(static_cast<double>(on[2]), rampFrame(1536), 1.0);
  restart();
  EXPECT_EQ(render(frames, 333), a);  // block-size independent
  restart();
  EXPECT_EQ(render(frames, 64), a);
  const auto x = exportWav(0);  // song export: ends at the clip end
  ASSERT_EQ(x.size(), a.size());
  EXPECT_EQ(x, a);
  // Seek into the ramp: the bar-5 note lands 100 frames later.
  musian_stop(e_);
  ASSERT_EQ(musian_seek(e_, on[2] - 100), 0);
  musian_play(e_);
  const auto s = onsets(render(1000));
  ASSERT_EQ(s.size(), 1u);
  EXPECT_EQ(s[0], 100);
}

TEST_F(TempoSeq, RampPatternModeAndExportLength) {
  ASSERT_EQ(musian_pattern_set_length(e_, 1, 80), 0);
  notes({0, 768, 1536});
  MusianTempoPoint ramp[2] = {{0, 120.0, 0}, {1536, 60.0, 0}};
  ASSERT_EQ(musian_set_tempo_map(e_, ramp, 2), 0);
  musian_play(e_);
  const int64_t loop = musian_tick_to_frame(e_, 1920);
  const auto a = render(static_cast<int>(loop) + 1000, 512);
  const auto on = onsets(a);
  ASSERT_EQ(on.size(), 4u);  // 3 + the next pass's first note
  EXPECT_NEAR(static_cast<double>(on[2]), rampFrame(1536), 1.0);
  EXPECT_EQ(on[3], loop);  // pattern loop length follows the map
  const auto x = exportWav(1);
  EXPECT_EQ(static_cast<int64_t>(x.size() / 2), loop);
  for (size_t i = 0; i < x.size(); ++i) ASSERT_EQ(x[i], a[i]) << i;
}

TEST_F(TempoSeq, StepsAcrossStepTempoChange) {
  for (int s : {0, 4, 8, 12}) ASSERT_EQ(musian_set_step(e_, ch_, s, 1), 0);
  MusianTempoPoint pts[2] = {{0, 120.0, 1}, {192, 60.0, 1}};  // beat 2 onwards at 60
  ASSERT_EQ(musian_set_tempo_map(e_, pts, 2), 0);
  const int t = musian_add_track(e_);
  ASSERT_GT(musian_add_pattern_clip(e_, t, 1, 0, musian_tick_to_frame(e_, 384), 0), 0);
  musian_set_song_mode(e_, 1);
  musian_play(e_);
  EXPECT_EQ(onsets(render(150000, 1000)), (std::vector<int64_t>{0, 24000, 48000, 96000}));
}

TEST_F(TempoSeq, NoMapUnchanged) {
  for (int s : {0, 4, 8, 12}) ASSERT_EQ(musian_set_step(e_, ch_, s, 1), 0);
  musian_play(e_);
  EXPECT_EQ(onsets(render(96000)), (std::vector<int64_t>{0, 24000, 48000, 72000}));
}

TEST_F(TempoSeq, AutomationClipAcrossTempoChange) {
  const int a = musian_automation_create(e_, 7, 0, 0, 0);  // master volume
  ASSERT_GT(a, 0);
  const float ticks[2] = {0.f, 384.f}, vals[2] = {0.f, 1.f};
  ASSERT_EQ(musian_automation_set_points(e_, a, ticks, vals, nullptr, nullptr, 2), 0);
  MusianTempoPoint pts[2] = {{0, 120.0, 1}, {192, 60.0, 1}};
  ASSERT_EQ(musian_set_tempo_map(e_, pts, 2), 0);
  const int t = musian_add_track(e_);
  ASSERT_GT(musian_add_automation_clip(e_, t, a, 0, musian_tick_to_frame(e_, 384), 0), 0);
  musian_set_song_mode(e_, 1);
  ASSERT_EQ(musian_seek(e_, musian_tick_to_frame(e_, 288)), 0);  // 48000 + 24000
  render(64);
  EXPECT_NEAR(musian_automation_value(e_, 7, 0, 0, 0), 0.75f, 1e-3f);
}

}  // namespace
