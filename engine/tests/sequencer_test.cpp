#include <gtest/gtest.h>

#include <cmath>
#include <filesystem>
#include <random>
#include <string>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;

class SequencerTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_seq_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  std::string dcWav(const std::string& name, int64_t frames, float v) {
    std::vector<float> data(static_cast<size_t>(frames * 2), v);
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
  int channel(int64_t frames = 100, float v = 0.5f, const std::string& name = "s.wav") {
    const int ch = musian_add_channel(eng_, dcWav(name, frames, v).c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  // Renders `frames` in odd-sized blocks; returns interleaved stereo.
  std::vector<float> render(int64_t frames, int block = 509) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    for (int64_t f = 0; f < frames; f += block) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - f));
      musian_render_offline(eng_, out.data() + f * 2, n);
    }
    return out;
  }
  static std::vector<int64_t> onsets(const std::vector<float>& out) {
    std::vector<int64_t> r;
    const int64_t n = static_cast<int64_t>(out.size() / 2);
    for (int64_t f = 0; f < n; ++f)
      if (out[f * 2] != 0.f && (f == 0 || out[(f - 1) * 2] == 0.f)) r.push_back(f);
    return r;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(SequencerTest, StepTriggersAtSixteenth) {
  ASSERT_EQ(musian_set_bpm(eng_, 120.0), 0);
  const int ch = channel();
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 4, 1), 0);
  musian_play(eng_);
  const auto on = onsets(render(30000));
  ASSERT_EQ(on.size(), 2u);
  EXPECT_NEAR(static_cast<double>(on[0]), 0.0, 1.0);
  EXPECT_NEAR(static_cast<double>(on[1]), 24000.0, 1.0);
}

// 480 BPM -> 1/16 = 1500 frames; 32 steps (2 bars) = 48000 frames per loop.
TEST_F(SequencerTest, PatternLoopsAndWrapsCleanly) {
  ASSERT_EQ(musian_set_bpm(eng_, 480.0), 0);
  ASSERT_EQ(musian_set_pattern_length(eng_, 32), 0);
  const int ch = channel();
  ASSERT_EQ(musian_set_step(eng_, ch, 15, 1), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  musian_play(eng_);
  const auto on = onsets(render(96000 + 1000));
  EXPECT_EQ(on, (std::vector<int64_t>{0, 22500, 48000, 70500, 96000}));
}

// 240 BPM -> 1/16 = 3000 frames; swing 1.0 delays odd steps by half a step.
TEST_F(SequencerTest, SwingDelaysEvenSteps) {
  ASSERT_EQ(musian_set_bpm(eng_, 240.0), 0);
  ASSERT_EQ(musian_set_swing(eng_, 1.0f), 0);
  const int ch = channel();
  ASSERT_EQ(musian_set_step(eng_, ch, 1, 1), 0);
  musian_play(eng_);
  EXPECT_EQ(onsets(render(10000)), (std::vector<int64_t>{4500}));
}

TEST_F(SequencerTest, MuteAndSoloSilence) {
  const int a = channel(100, 0.5f, "a.wav");
  const int b = channel(100, 0.25f, "b.wav");
  musian_set_step(eng_, a, 0, 1);
  musian_set_step(eng_, b, 0, 1);
  auto first = [&] {
    musian_stop(eng_);
    render(600);  // let the stop fade (10 ms) finish
    musian_play(eng_);
    return render(64)[10];
  };
  EXPECT_NEAR(first(), 0.78f * 0.75f, 1e-4f);  // default volume 0.78
  ASSERT_EQ(musian_set_channel_mute(eng_, a, 1), 0);
  EXPECT_NEAR(first(), 0.78f * 0.25f, 1e-4f);
  ASSERT_EQ(musian_set_channel_mute(eng_, a, 0), 0);
  ASSERT_EQ(musian_set_channel_solo(eng_, a, 1), 0);
  EXPECT_NEAR(first(), 0.78f * 0.5f, 1e-4f);
  ASSERT_EQ(musian_set_channel_mute(eng_, a, 1), 0);
  EXPECT_EQ(first(), 0.f);
}

TEST_F(SequencerTest, PanAndVolumeApplied) {
  const int ch = channel();
  musian_set_step(eng_, ch, 0, 1);
  ASSERT_EQ(musian_set_channel_volume(eng_, ch, 1.0f), 0);
  ASSERT_EQ(musian_set_channel_pan(eng_, ch, -1.0f), 0);
  musian_play(eng_);
  auto out = render(64);
  EXPECT_GT(out[20], 0.5f);  // equal-power law: hard left gets +3 dB
  EXPECT_EQ(out[21], 0.f);   // right silent
  const float full = out[20];
  ASSERT_EQ(musian_set_channel_volume(eng_, ch, 0.5f), 0);
  musian_stop(eng_);
  render(600);
  musian_play(eng_);
  out = render(64);
  EXPECT_NEAR(out[20], full * 0.5f, 1e-4f);
}

TEST_F(SequencerTest, RemoveChannelWhilePlaying) {
  const int ch = channel(kRate);
  musian_set_step(eng_, ch, 0, 1);
  musian_play(eng_);
  auto out = render(1000);
  EXPECT_NE(out[1998], 0.f);
  ASSERT_EQ(musian_remove_channel(eng_, ch), 0);
  out = render(1000);  // fades out over 10 ms (declick), then silent
  EXPECT_NE(out[0], 0.f);
  for (size_t i = 2 * 480; i < out.size(); ++i) EXPECT_EQ(out[i], 0.f);
  out = render(1000);
  for (float s : out) EXPECT_EQ(s, 0.f);
  EXPECT_EQ(musian_remove_channel(eng_, ch), -100);
}

TEST_F(SequencerTest, SongModeIgnoresPattern) {
  const int ch = channel();
  musian_set_step(eng_, ch, 0, 1);
  const int t = musian_add_track(eng_);
  ASSERT_GT(musian_load_clip(eng_, t, dcWav("clip.wav", 1000, 0.25f).c_str(), 0), 0);
  // PAT (default): the pattern plays, the timeline does not.
  musian_play(eng_);
  EXPECT_NEAR(render(64)[10], 0.78f * 0.5f, 1e-4f);
  musian_stop(eng_);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  render(600);
  musian_play(eng_);
  EXPECT_NEAR(render(64)[10], 0.25f, 1e-4f);  // timeline only
  ASSERT_EQ(musian_set_song_mode(eng_, 0), 0);
  musian_stop(eng_);
  render(600);
  musian_play(eng_);
  EXPECT_NEAR(render(64)[10], 0.78f * 0.5f, 1e-4f);
}

TEST_F(SequencerTest, PreviewPlaysImmediately) {
  const int ch = channel();
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);  // transport stopped
  auto out = render(64);
  EXPECT_NEAR(out[0], 0.78f * 0.5f, 1e-4f);
  EXPECT_EQ(musian_preview_channel(eng_, ch + 99), -100);
}

TEST_F(SequencerTest, ParameterRangeRejections) {
  const int ch = channel();
  EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.25f), 0);
  EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.26f), -1);
  EXPECT_EQ(musian_set_channel_volume(eng_, ch, -0.1f), -1);
  EXPECT_EQ(musian_set_channel_volume(eng_, ch, NAN), -1);
  EXPECT_EQ(musian_set_channel_pan(eng_, ch, 1.01f), -1);
  EXPECT_EQ(musian_set_channel_pan(eng_, ch, NAN), -1);
  EXPECT_EQ(musian_set_channel_volume(eng_, ch + 50, 0.5f), -100);
  EXPECT_EQ(musian_set_channel_mute(eng_, ch + 50, 1), -100);
  EXPECT_EQ(musian_set_step(eng_, ch, 16, 1), -1);  // default length 16
  EXPECT_EQ(musian_set_step(eng_, ch, -1, 1), -1);
  EXPECT_EQ(musian_set_step(eng_, ch + 50, 0, 1), -100);
  EXPECT_EQ(musian_set_pattern_length(eng_, 0), -1);
  EXPECT_EQ(musian_set_pattern_length(eng_, 513), -1);
  EXPECT_EQ(musian_set_pattern_length(eng_, 512), 0);
  EXPECT_EQ(musian_set_step(eng_, ch, 511, 1), 0);
  EXPECT_EQ(musian_set_swing(eng_, -0.01f), -1);
  EXPECT_EQ(musian_set_swing(eng_, 1.01f), -1);
  EXPECT_EQ(musian_set_swing(eng_, NAN), -1);
  EXPECT_EQ(musian_set_song_mode(eng_, 2), -1);
  EXPECT_EQ(musian_add_channel(eng_, (dir_ / "missing.wav").string().c_str()), -1);
  EXPECT_EQ(musian_add_channel(eng_, nullptr), -1);
  EXPECT_EQ(musian_add_channel(nullptr, "x"), -1);
}
