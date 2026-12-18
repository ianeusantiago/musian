#include "musian/musian_engine.h"

#include <gtest/gtest.h>

#include <cmath>
#include <limits>
#include <vector>

namespace {

constexpr int kRate = 48000;

struct MetroTest : ::testing::Test {
  void SetUp() override {
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
    musian_set_song_mode(eng_, 1);  // timeline tests: SONG mode (PAT is the default)
  }
  void TearDown() override { musian_destroy(eng_); }

  std::vector<float> render(int frames) {
    std::vector<float> out(static_cast<size_t>(frames) * 2, 0.f);
    musian_render_offline(eng_, out.data(), frames);
    return out;
  }
  static bool nonzero(const std::vector<float>& o, int f) {
    return std::fabs(o[static_cast<size_t>(f) * 2]) > 1e-7f;
  }
  // Frames where a burst starts (nonzero after >= 200 frames of silence).
  static std::vector<int> burstStarts(const std::vector<float>& o) {
    std::vector<int> starts;
    int quiet = 1000;
    const int n = static_cast<int>(o.size() / 2);
    for (int f = 0; f < n; ++f) {
      if (nonzero(o, f)) {
        if (quiet >= 200) starts.push_back(f);
        quiet = 0;
      } else {
        ++quiet;
      }
    }
    return starts;
  }
  static int crossings(const std::vector<float>& o, int from, int count) {
    int n = 0;
    for (int f = from + 1; f < from + count; ++f) {
      const float a = o[static_cast<size_t>(f - 1) * 2], b = o[static_cast<size_t>(f) * 2];
      if ((a < 0.f) != (b < 0.f)) ++n;
    }
    return n;
  }
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(MetroTest, MetronomeClicksOnEachBeat) {
  ASSERT_EQ(musian_set_bpm(eng_, 120.0), 0);
  ASSERT_EQ(musian_set_metronome(eng_, 1), 0);
  musian_play(eng_);
  const auto out = render(2 * kRate);
  const auto starts = burstStarts(out);
  ASSERT_EQ(starts.size(), 4u);
  const int expect[] = {0, 24000, 48000, 72000};
  for (int i = 0; i < 4; ++i) EXPECT_NEAR(starts[i], expect[i], 1);
  // Silence between bursts (click is ~2 ms = 96 frames).
  for (int f = 200; f < 24000; ++f) ASSERT_FALSE(nonzero(out, f)) << f;
  // -12 dBFS peak.
  float pk = 0.f;
  for (int f = 0; f < 200; ++f) pk = std::fmax(pk, std::fabs(out[static_cast<size_t>(f) * 2]));
  EXPECT_NEAR(pk, std::pow(10.f, -12.f / 20.f), 0.01f);
}

TEST_F(MetroTest, MetronomeOffIsSilent) {
  musian_play(eng_);
  const auto out = render(kRate);
  for (float s : out) ASSERT_EQ(s, 0.f);
}

TEST_F(MetroTest, MetronomeAccentsDownbeat) {
  ASSERT_EQ(musian_set_metronome(eng_, 1), 0);
  musian_play(eng_);
  const auto out = render(2 * kRate);
  // 2 ms burst: 1500 Hz ~ 6 crossings, 1000 Hz ~ 4.
  EXPECT_NEAR(crossings(out, 0, 96), 6, 1);
  EXPECT_NEAR(crossings(out, 24000, 96), 4, 1);
  EXPECT_NEAR(crossings(out, 48000, 96), 4, 1);
}

TEST_F(MetroTest, MetronomeOnLoopWrap) {
  ASSERT_EQ(musian_set_loop(eng_, 0, 36000, 1), 0);
  ASSERT_EQ(musian_set_metronome(eng_, 1), 0);
  musian_play(eng_);
  const auto out = render(36000 + 1000);
  // Wrap lands at output frame 36000 -> timeline 0 -> click again.
  EXPECT_TRUE(nonzero(out, 36000 + 5));
  for (int f = 36000 - 100; f < 36000; ++f) EXPECT_FALSE(nonzero(out, f)) << f;
  EXPECT_TRUE(nonzero(out, 36000));
}

TEST_F(MetroTest, MasterVolumeScalesMetronome) {
  ASSERT_EQ(musian_set_metronome(eng_, 1), 0);
  musian_set_master_volume(eng_, 0.5f);
  musian_play(eng_);
  const auto out = render(200);
  float pk = 0.f;
  for (int f = 0; f < 200; ++f) pk = std::fmax(pk, std::fabs(out[static_cast<size_t>(f) * 2]));
  EXPECT_NEAR(pk, 0.5f * std::pow(10.f, -12.f / 20.f), 0.005f);
}

TEST_F(MetroTest, MasterVolumeClampsAndIgnoresNaN) {
  ASSERT_EQ(musian_set_metronome(eng_, 1), 0);
  auto peak = [&] {
    musian_stop(eng_);
    musian_play(eng_);
    const auto out = render(200);
    float pk = 0.f;
    for (int f = 0; f < 200; ++f) pk = std::fmax(pk, std::fabs(out[static_cast<size_t>(f) * 2]));
    return pk;
  };
  const float full = peak();
  ASSERT_GT(full, 0.1f);
  musian_set_master_volume(eng_, 0.5f);
  EXPECT_NEAR(peak(), 0.5f * full, 1e-4f);
  musian_set_master_volume(eng_, std::numeric_limits<float>::quiet_NaN());
  EXPECT_NEAR(peak(), 0.5f * full, 1e-4f);
  musian_set_master_volume(eng_, 2.f);
  EXPECT_NEAR(peak(), full, 1e-4f);
  musian_set_master_volume(eng_, 0.f);
  EXPECT_EQ(peak(), 0.f);
}
