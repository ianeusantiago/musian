#include <gtest/gtest.h>

#include <cmath>
#include <filesystem>
#include <memory>
#include <random>
#include <string>
#include <vector>

#include "core/stretcher.h"
#include "dr_wav.h"
#include "engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;


// Dominant frequency from zero crossings over the middle half of `x`.
double zeroCrossHz(const std::vector<float>& x) {
  const size_t a = x.size() / 4, b = x.size() * 3 / 4;
  int crossings = 0;
  for (size_t i = a + 1; i < b; ++i)
    if ((x[i - 1] < 0.f) != (x[i] < 0.f)) ++crossings;
  return crossings / 2.0 / (static_cast<double>(b - a) / kRate);
}

musian::AudioBuffer sine(int64_t frames, double hz) {
  musian::AudioBuffer b;
  b.channels = 2;
  b.frames = frames;
  b.data.assign(2, std::vector<float>(static_cast<size_t>(frames)));
  for (int64_t i = 0; i < frames; ++i)
    b.data[0][i] = b.data[1][i] = static_cast<float>(0.5 * std::sin(2 * kPi * hz * i / kRate));
  return b;
}

class StretchTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_stretch_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
  }
  void TearDown() override {
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  std::string wav(const std::string& name, const musian::AudioBuffer& b) {
    std::vector<float> data(static_cast<size_t>(b.frames * 2));
    for (int64_t i = 0; i < b.frames; ++i) {
      data[i * 2] = b.data[0][i];
      data[i * 2 + 1] = b.data[1][i];
    }
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav w;
    EXPECT_TRUE(drwav_init_file_write(&w, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&w, static_cast<drwav_uint64>(b.frames), data.data());
    drwav_uninit(&w);
    return path;
  }
  // Song-mode engine with one clip of `b` at frame 0.
  int loadClip(musian::Engine& e, const musian::AudioBuffer& b) {
    EXPECT_EQ(e.setSongMode(true), 0);
    const int t = e.addTrack();
    return e.loadClip(t, wav("clip.wav", b), 0);
  }
  fs::path dir_;
};

}  // namespace

TEST(Stretcher, StretchKeepsPitch) {
  const auto src = sine(kRate * 2, 1000.0);
  const double ratio = 100.0 / 120.0;  // original 100 BPM played at 120
  auto out = musian::stretchBuffer(src, ratio, kRate);
  ASSERT_TRUE(out);
  EXPECT_NEAR(static_cast<double>(out->frames), src.frames * ratio, src.frames * ratio * 0.01);
  ASSERT_EQ(out->channels, 2);
  EXPECT_NEAR(zeroCrossHz(out->data[0]), 1000.0, 20.0);
}

TEST_F(StretchTest, EngineClipLengthFollowsProjectBpm) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate * 2, 1000.0));
  ASSERT_GT(id, 0);
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);  // project BPM is 120
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate * 2 * 100.0 / 120.0, kRate * 2 * 0.01);
}

TEST_F(StretchTest, StretchOffPlaysOriginal) {
  musian::Engine e(kRate, nullptr);
  ASSERT_EQ(e.setStretchEnabled(false), 0);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(id), kRate);
  EXPECT_EQ(e.stretchJobsRun(), 0);
  // Turning it on stretches; off again returns the original immediately.
  ASSERT_EQ(e.setStretchEnabled(true), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_LT(e.clipLength(id), kRate);
  ASSERT_EQ(e.setStretchEnabled(false), 0);
  EXPECT_EQ(e.clipLength(id), kRate);
}

TEST_F(StretchTest, BpmChangeSwapsAfterWorker) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  e.pauseStretchWorker(true);
  ASSERT_EQ(e.setOriginalBpm(id, false, 120.0), 0);
  ASSERT_EQ(e.setBpm(150.0), 0);
  const uint64_t gen = e.stretchGeneration();
  // Still the old (original) buffer while the worker has not finished.
  EXPECT_EQ(e.clipLength(id), kRate);
  std::vector<float> out(512 * 2);
  e.play();
  e.renderOffline(out.data(), 512);  // renders the old buffer without waiting
  EXPECT_EQ(e.clipLength(id), kRate);
  e.pauseStretchWorker(false);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_GT(e.stretchGeneration(), gen);
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate * 120.0 / 150.0, kRate * 0.01);
  e.renderOffline(out.data(), 512);  // new buffer reaches the audio thread
  // Audio thread: no allocation by design — the swap is a snapshot publish
  // (pointer pop/push on SPSC queues); buffers are freed on the control thread.
}

TEST_F(StretchTest, CacheReusedWhenToggledBack) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  const int64_t stretched = e.clipLength(id);
  EXPECT_EQ(e.stretchJobsRun(), 1);
  ASSERT_EQ(e.setBpm(100.0), 0);  // ratio 1: original, no job
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.clipLength(id), kRate);
  ASSERT_EQ(e.setBpm(120.0), 0);  // back: cache hit, applied at once
  EXPECT_EQ(e.clipLength(id), stretched);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), 1);
}

TEST_F(StretchTest, ChannelAndRegionAndValidation) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate, 1000.0));
  EXPECT_EQ(e.setOriginalBpm(id, false, 5.0), -1);
  EXPECT_EQ(e.setOriginalBpm(id, false, 1000.0), -1);
  EXPECT_EQ(e.setOriginalBpm(9999, false, 100.0), musian::Engine::kUnknownTrack);
  EXPECT_EQ(e.setOriginalBpm(9999, true, 100.0), musian::Engine::kUnknownTrack);
  // A trimmed region is rescaled to the stretched buffer.
  ASSERT_EQ(e.setClipRegion(id, kRate / 4, kRate / 2), 0);
  ASSERT_EQ(e.setOriginalBpm(id, false, 60.0), 0);  // 60 -> 120: half length
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 4.0, kRate * 0.01);
  ASSERT_EQ(e.setOriginalBpm(id, false, 0.0), 0);  // unknown: original again
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2.0, 2.0);

  const int ch = e.addChannel(wav("ch.wav", sine(kRate / 2, 500.0)));
  ASSERT_GT(ch, 0);
  const int jobs = e.stretchJobsRun();
  EXPECT_EQ(e.setOriginalBpm(ch, true, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), jobs + 1);
}

TEST_F(StretchTest, CacheKeepsCurrentAndPreviousRatioOnly) {
  musian::Engine e(kRate, nullptr);
  const int id = loadClip(e, sine(kRate / 2, 1000.0));
  ASSERT_EQ(e.setOriginalBpm(id, false, 100.0), 0);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  for (double bpm : {110.0, 125.0, 140.0, 90.0, 130.0}) {
    ASSERT_EQ(e.setBpm(bpm), 0);
    ASSERT_TRUE(e.waitStretchIdle(20000));
    EXPECT_LE(e.stretchCachedForClip(id), 2);
  }
  EXPECT_EQ(e.stretchCachedForClip(id), 2);
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2 * 100.0 / 130.0, kRate * 0.01);
  const int jobs = e.stretchJobsRun();
  ASSERT_EQ(e.setBpm(90.0), 0);  // previous ratio: instant, no job
  EXPECT_NEAR(static_cast<double>(e.clipLength(id)), kRate / 2 * 100.0 / 90.0, kRate * 0.01);
  ASSERT_TRUE(e.waitStretchIdle(20000));
  EXPECT_EQ(e.stretchJobsRun(), jobs);
}
