#include "core/tempo_map.h"

#include <gtest/gtest.h>

#include <cmath>
#include <vector>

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

}  // namespace
