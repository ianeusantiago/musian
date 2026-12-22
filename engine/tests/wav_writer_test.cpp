#include "io/wav_writer.h"

#include <gtest/gtest.h>

#include <cmath>
#include <filesystem>
#include <vector>

#include "test_dir.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::WavWriter;

namespace {
fs::path tmpDir(const char* name) {
  fs::path d = processTempDir() / "wav" / name;
  fs::remove_all(d);
  fs::create_directories(d);
  return d;
}
}  // namespace

TEST(WavWriter, HeaderFieldsForEachFormat) {
  const fs::path d = tmpDir("header");
  const WavWriter::Format fmts[] = {WavWriter::kPcm16, WavWriter::kPcm24, WavWriter::kFloat32};
  const int bits[] = {16, 24, 32};
  for (int k = 0; k < 3; ++k)
    for (int ch = 1; ch <= 2; ++ch) {
      const fs::path p = d / ("f" + std::to_string(k) + "_" + std::to_string(ch) + ".wav");
      WavWriter w;
      ASSERT_TRUE(w.open(p, 44100, ch, fmts[k]));
      std::vector<float> L(101, 0.25f), R(101, -0.25f);
      ASSERT_TRUE(w.write(L.data(), R.data(), 101));
      ASSERT_TRUE(w.finish());
      EXPECT_FALSE(fs::exists(fs::path(p) += ".tmp"));
      const auto r = wavtest::read(p);
      ASSERT_TRUE(r.ok) << p;
      const uint32_t align = static_cast<uint32_t>(bits[k] / 8 * ch);
      EXPECT_EQ(r.format, k == 2 ? 3 : 1);
      EXPECT_EQ(r.fmtSize, 16u);
      EXPECT_EQ(r.channels, ch);
      EXPECT_EQ(r.sampleRate, 44100u);
      EXPECT_EQ(r.bits, bits[k]);
      EXPECT_EQ(r.blockAlign, align);
      EXPECT_EQ(r.byteRate, 44100u * align);
      EXPECT_EQ(r.dataSize, 101u * align);
      const size_t pad = (101u * align) & 1u;  // odd data chunk gets a pad byte
      EXPECT_EQ(r.fileSize, 44u + 101u * align + pad);
      EXPECT_EQ(r.riffSize, r.fileSize - 8);
      EXPECT_EQ(r.frames(), 101u);
    }
}

TEST(WavWriter, IntegerRoundTripWithinDitherAndClips) {
  const fs::path d = tmpDir("int");
  for (auto fmt : {WavWriter::kPcm16, WavWriter::kPcm24}) {
    const double fs_ = fmt == WavWriter::kPcm16 ? 32767.0 : 8388607.0;
    const int n = 4800;
    std::vector<float> L(n), R(n);
    for (int i = 0; i < n; ++i) {
      L[i] = 0.9f * static_cast<float>(std::sin(i * 0.01));
      R[i] = -L[i];
    }
    L[10] = 1.5f;   // over full scale: clip, never wrap
    R[10] = -1.5f;
    L[11] = 1.0f;
    R[11] = -1.0f;
    const fs::path p = d / (fmt == WavWriter::kPcm16 ? "a16.wav" : "a24.wav");
    WavWriter w;
    ASSERT_TRUE(w.open(p, 48000, 2, fmt));
    ASSERT_TRUE(w.write(L.data(), R.data(), n));
    ASSERT_TRUE(w.finish());
    const auto r = wavtest::read(p);
    ASSERT_TRUE(r.ok);
    ASSERT_EQ(r.ints.size(), static_cast<size_t>(2 * n));
    const int32_t hi = static_cast<int32_t>(fs_), lo = -hi - 1;
    for (int i = 0; i < n; ++i) {
      if (i == 10) continue;  // clipped, checked below
      EXPECT_LE(std::fabs(r.ints[2 * i] - L[i] * fs_), 1.5 + 1e-9) << i;
      EXPECT_LE(std::fabs(r.ints[2 * i + 1] - R[i] * fs_), 1.5 + 1e-9) << i;
    }
    EXPECT_GE(r.ints[20], hi - 1);  // +1.5 -> full scale (+-1 LSB dither), not negative
    EXPECT_GE(r.ints[21], lo);
    EXPECT_LE(r.ints[21], lo + 1);
    EXPECT_GE(r.ints[22], hi - 1);
    EXPECT_LE(r.ints[23], -hi + 1);
  }
}

TEST(WavWriter, FloatExactAndMonoIsAverage) {
  const fs::path d = tmpDir("float");
  const int n = 1000;
  std::vector<float> L(n), R(n);
  for (int i = 0; i < n; ++i) {
    L[i] = static_cast<float>(std::sin(i * 0.37)) * 1.7f;  // float keeps > 1.0
    R[i] = static_cast<float>(std::cos(i * 0.11)) * 0.3f;
  }
  WavWriter st, mo;
  ASSERT_TRUE(st.open(d / "st.wav", 48000, 2, WavWriter::kFloat32));
  ASSERT_TRUE(mo.open(d / "mo.wav", 48000, 1, WavWriter::kFloat32));
  ASSERT_TRUE(st.write(L.data(), R.data(), n));
  ASSERT_TRUE(mo.write(L.data(), R.data(), n));
  ASSERT_TRUE(st.finish());
  ASSERT_TRUE(mo.finish());
  const auto a = wavtest::read(d / "st.wav");
  const auto b = wavtest::read(d / "mo.wav");
  ASSERT_EQ(a.floats.size(), static_cast<size_t>(2 * n));
  ASSERT_EQ(b.floats.size(), static_cast<size_t>(n));
  for (int i = 0; i < n; ++i) {
    EXPECT_EQ(a.floats[2 * i], L[i]);
    EXPECT_EQ(a.floats[2 * i + 1], R[i]);
    EXPECT_EQ(b.floats[i], 0.5f * (L[i] + R[i]));
  }
}

TEST(WavWriter, AbortDeletesTemporaryAndWritesNothing) {
  const fs::path d = tmpDir("abort");
  {
    WavWriter w;
    ASSERT_TRUE(w.open(d / "x.wav", 48000, 2, WavWriter::kPcm16));
    std::vector<float> z(64, 0.f);
    ASSERT_TRUE(w.write(z.data(), z.data(), 64));
    EXPECT_TRUE(fs::exists(d / "x.wav.tmp"));
    EXPECT_FALSE(fs::exists(d / "x.wav"));
  }  // destructor aborts
  EXPECT_TRUE(fs::is_empty(d));
}

TEST(WavWriter, DitherIsDeterministicPerSeed) {
  const fs::path d = tmpDir("seed");
  std::vector<float> L(500, 0.1234f), R(500, -0.2f);
  for (const char* name : {"a.wav", "b.wav"}) {
    WavWriter w;
    ASSERT_TRUE(w.open(d / name, 48000, 2, WavWriter::kPcm16, 42));
    ASSERT_TRUE(w.write(L.data(), R.data(), 500));
    ASSERT_TRUE(w.finish());
  }
  EXPECT_EQ(wavtest::read(d / "a.wav").bytes, wavtest::read(d / "b.wav").bytes);
}

TEST(WavWriter, FailsCleanlyBeforeRiffLimit) {
  const fs::path d = tmpDir("limit");
  const fs::path p = d / "big.wav";
  WavWriter w;
  ASSERT_TRUE(w.open(p, 44100, 2, WavWriter::kFloat32));
  w.setMaxDataBytes(100 * 8);
  std::vector<float> L(101, 0.1f), R(101, 0.1f);
  ASSERT_TRUE(w.write(L.data(), R.data(), 100));
  EXPECT_FALSE(w.write(L.data(), R.data(), 1));
  EXPECT_FALSE(w.finish());
  EXPECT_FALSE(fs::exists(p));
  EXPECT_FALSE(fs::exists(fs::path(p) += ".tmp"));
}
