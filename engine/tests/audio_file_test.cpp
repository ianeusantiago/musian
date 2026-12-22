#include "io/audio_file.h"

#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <random>
#include <vector>

#include "dr_wav.h"

namespace fs = std::filesystem;
using musian::LoadError;
using musian::loadAudioFile;

namespace {

constexpr double kPi = 3.14159265358979323846;

class AudioFileTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_audio_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
  }
  void TearDown() override {
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }

  std::string writeSineWav(const std::string& name, int channels, int rate,
                           int64_t frames, float amp = 0.5f) {
    std::vector<float> interleaved(static_cast<size_t>(frames * channels));
    for (int64_t i = 0; i < frames; ++i) {
      const float s = amp * static_cast<float>(std::sin(2.0 * kPi * 1000.0 * i / rate));
      for (int c = 0; c < channels; ++c) interleaved[i * channels + c] = s;
    }
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = static_cast<drwav_uint32>(channels);
    fmt.sampleRate = static_cast<drwav_uint32>(rate);
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav wav;
    EXPECT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&wav, static_cast<drwav_uint64>(frames), interleaved.data());
    drwav_uninit(&wav);
    return path;
  }

  fs::path dir_;
};

}  // namespace

TEST_F(AudioFileTest, LoadsStereoWav48k) {
  auto r = loadAudioFile(writeSineWav("s.wav", 2, 48000, 48000), 48000);
  ASSERT_EQ(r.error, LoadError::None);
  ASSERT_TRUE(r.buffer);
  EXPECT_EQ(r.sourceRate, 48000);
  EXPECT_EQ(r.buffer->frames, 48000);
  EXPECT_EQ(r.buffer->channels, 2);
}

TEST_F(AudioFileTest, Utf8PathsWithAccents) {
  const fs::path to = dir_ / fs::path(u8"Gravações") / fs::path(u8"voz ã.wav");
  fs::create_directories(to.parent_path());
  fs::rename(writeSineWav("plain.wav", 1, 44100, 4410), to);
  const auto u = to.u8string();
  const std::string path(u.begin(), u.end());
  EXPECT_EQ(loadAudioFile(path, 48000).error, LoadError::None);
  EXPECT_EQ(musian::loadAudioFileNative(path, 60).error, LoadError::None);
}

TEST_F(AudioFileTest, MonoBecomesStereo) {
  auto r = loadAudioFile(writeSineWav("m.wav", 1, 48000, 48000, 0.5f), 48000);
  ASSERT_EQ(r.error, LoadError::None);
  ASSERT_EQ(r.buffer->channels, 2);
  const auto& L = r.buffer->data[0];
  const auto& R = r.buffer->data[1];
  ASSERT_EQ(L.size(), R.size());
  float peak = 0.f;
  for (size_t i = 0; i < L.size(); ++i) {
    ASSERT_EQ(L[i], R[i]);
    peak = std::max(peak, std::fabs(L[i]));
  }
  float srcPeak = 0.f;
  for (int i = 0; i < 48000; ++i)
    srcPeak = std::max(srcPeak, std::fabs(0.5f * static_cast<float>(std::sin(2.0 * kPi * 1000.0 * i / 48000))));
  EXPECT_NEAR(peak, srcPeak, 1e-6);
}

TEST_F(AudioFileTest, Resamples44100To48000) {
  auto r = loadAudioFile(writeSineWav("r.wav", 2, 44100, 44100), 48000);
  ASSERT_EQ(r.error, LoadError::None);
  EXPECT_EQ(r.sourceRate, 44100);
  EXPECT_NEAR(static_cast<double>(r.buffer->frames), 48000.0, 2.0);
  const auto& L = r.buffer->data[0];
  // Measure frequency by rising zero crossings over the interior (skip edges).
  const size_t a = 2400, b = L.size() - 2400;
  int crossings = 0;
  size_t first = 0, last = 0;
  for (size_t i = a + 1; i < b; ++i) {
    if (L[i - 1] < 0.f && L[i] >= 0.f) {
      if (crossings == 0) first = i;
      last = i;
      ++crossings;
    }
  }
  ASSERT_GT(crossings, 10);
  const double hz = (crossings - 1) * 48000.0 / static_cast<double>(last - first);
  EXPECT_NEAR(hz, 1000.0, 2.0);
}

TEST_F(AudioFileTest, MissingFile) {
  auto r = loadAudioFile((dir_ / "nope.wav").string(), 48000);
  EXPECT_EQ(r.error, LoadError::NotFound);
  EXPECT_FALSE(r.buffer);
}

TEST_F(AudioFileTest, GarbageFile) {
  const auto p = dir_ / "g.wav";
  std::mt19937 rng(42);
  std::ofstream f(p, std::ios::binary);
  for (int i = 0; i < 4096; ++i) f.put(static_cast<char>(rng() & 0xFF));
  f.close();
  auto r = loadAudioFile(p.string(), 48000);
  EXPECT_TRUE(r.error == LoadError::Corrupt || r.error == LoadError::Unsupported);
  EXPECT_FALSE(r.buffer);
}

TEST_F(AudioFileTest, TxtExtension) {
  const auto p = dir_ / "a.txt";
  std::ofstream(p) << "hello";
  auto r = loadAudioFile(p.string(), 48000);
  EXPECT_EQ(r.error, LoadError::Unsupported);
}

TEST_F(AudioFileTest, ResampleAddsNoStartDelay) {
  constexpr int64_t kFrames = 44100, kImpulse = 10000;
  std::vector<float> mono(kFrames, 0.f);
  mono[kImpulse] = 1.f;
  drwav_data_format fmt{};
  fmt.container = drwav_container_riff;
  fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
  fmt.channels = 1;
  fmt.sampleRate = 44100;
  fmt.bitsPerSample = 32;
  const std::string path = (dir_ / "imp.wav").string();
  drwav wav;
  ASSERT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
  drwav_write_pcm_frames(&wav, kFrames, mono.data());
  drwav_uninit(&wav);

  auto r = loadAudioFile(path, 48000);
  ASSERT_EQ(r.error, LoadError::None);
  const auto& L = r.buffer->data[0];
  const auto peak = std::max_element(L.begin(), L.end(),
      [](float a, float b) { return std::fabs(a) < std::fabs(b); }) - L.begin();
  const auto expected = std::llround(kImpulse * 48000.0 / 44100.0);
  EXPECT_NEAR(static_cast<double>(peak), static_cast<double>(expected), 1.0);
}
