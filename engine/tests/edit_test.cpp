#include "edit/edit_buffer.h"

#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <random>
#include <string>
#include <vector>

#include "dr_wav.h"
#include "engine.h"
#include "musian/musian_engine.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::EditBuffer;
using Planes = std::vector<std::vector<float>>;

namespace {

constexpr double kPi = 3.14159265358979323846;

class EditTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_edit_test_" + std::to_string(std::random_device{}()) + "_" +
                                        ::testing::UnitTest::GetInstance()->current_test_info()->name());
    fs::create_directories(dir_);
  }
  void TearDown() override {
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }

  // planes[c][i]; float-32 or pcm16.
  std::string writeWav(const std::string& name, int rate, const Planes& p, bool pcm16 = false) {
    const int ch = static_cast<int>(p.size());
    const size_t n = p[0].size();
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = pcm16 ? DR_WAVE_FORMAT_PCM : DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = static_cast<drwav_uint32>(ch);
    fmt.sampleRate = static_cast<drwav_uint32>(rate);
    fmt.bitsPerSample = pcm16 ? 16 : 32;
    const std::string path = (dir_ / name).string();
    drwav wav;
    EXPECT_TRUE(drwav_init_file_write(&wav, path.c_str(), &fmt, nullptr));
    if (pcm16) {
      std::vector<int16_t> d(n * ch);
      for (size_t i = 0; i < n; ++i)
        for (int c = 0; c < ch; ++c) d[i * ch + c] = static_cast<int16_t>(std::lround(p[c][i] * 32767.f));
      drwav_write_pcm_frames(&wav, n, d.data());
    } else {
      std::vector<float> d(n * ch);
      for (size_t i = 0; i < n; ++i)
        for (int c = 0; c < ch; ++c) d[i * ch + c] = p[c][i];
      drwav_write_pcm_frames(&wav, n, d.data());
    }
    drwav_uninit(&wav);
    return path;
  }

  fs::path dir_;
};

Planes sine(int ch, int64_t n, int rate, float amp = 0.5f) {
  Planes p(static_cast<size_t>(ch), std::vector<float>(static_cast<size_t>(n)));
  for (int c = 0; c < ch; ++c)
    for (int64_t i = 0; i < n; ++i)
      p[c][i] = amp * static_cast<float>(std::sin(2.0 * kPi * (440.0 + 110.0 * c) * i / rate));
  return p;
}

Planes noise(int ch, int64_t n, uint32_t seed = 7) {
  std::mt19937 rng(seed);
  std::uniform_real_distribution<float> d(-0.9f, 0.9f);
  Planes p(static_cast<size_t>(ch), std::vector<float>(static_cast<size_t>(n)));
  for (auto& c : p)
    for (auto& v : c) v = d(rng);
  return p;
}

Planes dc(int ch, int64_t n, float v = 1.f) {
  return Planes(static_cast<size_t>(ch), std::vector<float>(static_cast<size_t>(n), v));
}

Planes snapshot(const EditBuffer& b) {
  Planes p;
  for (int c = 0; c < b.channels(); ++c) p.push_back(b.channel(c));
  return p;
}

bool bitEqual(const Planes& a, const Planes& b) {
  if (a.size() != b.size()) return false;
  for (size_t c = 0; c < a.size(); ++c) {
    if (a[c].size() != b[c].size()) return false;
    if (!a[c].empty() && std::memcmp(a[c].data(), b[c].data(), a[c].size() * sizeof(float)) != 0) return false;
  }
  return true;
}

bool finite(const EditBuffer& b) {
  for (int c = 0; c < b.channels(); ++c)
    for (float v : b.channel(c))
      if (!std::isfinite(v)) return false;
  return true;
}

// --- minimal FLAC writer (16-bit, verbatim subframes, independent channels) ---
struct Bits {
  std::vector<uint8_t> out;
  uint32_t acc = 0;
  int n = 0;
  void put(uint64_t v, int bits) {
    for (int i = bits - 1; i >= 0; --i) {
      acc = (acc << 1) | static_cast<uint32_t>((v >> i) & 1);
      if (++n == 8) {
        out.push_back(static_cast<uint8_t>(acc));
        acc = 0;
        n = 0;
      }
    }
  }
  void align() {
    while (n) put(0, 1);
  }
};
uint8_t crc8(const uint8_t* d, size_t n) {
  uint8_t c = 0;
  for (size_t i = 0; i < n; ++i) {
    c ^= d[i];
    for (int k = 0; k < 8; ++k) c = static_cast<uint8_t>((c & 0x80) ? (c << 1) ^ 0x07 : c << 1);
  }
  return c;
}
uint16_t crc16(const uint8_t* d, size_t n) {
  uint16_t c = 0;
  for (size_t i = 0; i < n; ++i) {
    c ^= static_cast<uint16_t>(d[i] << 8);
    for (int k = 0; k < 8; ++k) c = static_cast<uint16_t>((c & 0x8000) ? (c << 1) ^ 0x8005 : c << 1);
  }
  return c;
}
void writeFlac(const fs::path& path, int rate, const std::vector<std::vector<int16_t>>& p) {
  const int ch = static_cast<int>(p.size());
  const uint64_t total = p[0].size();
  constexpr int kBlock = 4096;
  Bits b;
  b.out = {'f', 'L', 'a', 'C'};
  b.put(1, 1);
  b.put(0, 7);
  b.put(34, 24);
  b.put(16, 16);
  b.put(kBlock, 16);
  b.put(0, 24);
  b.put(0, 24);
  b.put(static_cast<uint64_t>(rate), 20);
  b.put(static_cast<uint64_t>(ch - 1), 3);
  b.put(15, 5);
  b.put(total, 36);
  for (int i = 0; i < 16; ++i) b.put(0, 8);
  uint64_t frameNo = 0;
  for (uint64_t s = 0; s < total; s += kBlock, ++frameNo) {
    const uint64_t len = std::min<uint64_t>(kBlock, total - s);
    Bits f;
    f.put(0xFFF8, 16);
    f.put(7, 4);  // 16-bit block size - 1 follows
    f.put(0, 4);  // rate from STREAMINFO
    f.put(ch == 1 ? 0 : 1, 4);
    f.put(4, 3);  // 16 bits/sample
    f.put(0, 1);
    ASSERT_LT(frameNo, 128u);
    f.put(frameNo, 8);  // UTF-8 coded, < 128
    f.put(len - 1, 16);
    f.put(crc8(f.out.data(), f.out.size()), 8);
    for (int c = 0; c < ch; ++c) {
      f.put(0x02, 8);  // verbatim
      for (uint64_t i = 0; i < len; ++i) f.put(static_cast<uint16_t>(p[c][s + i]), 16);
    }
    f.align();
    f.put(crc16(f.out.data(), f.out.size()), 16);
    b.out.insert(b.out.end(), f.out.begin(), f.out.end());
  }
  std::ofstream(path, std::ios::binary).write(reinterpret_cast<const char*>(b.out.data()),
                                              static_cast<std::streamsize>(b.out.size()));
}

}  // namespace

// ---------------- open / info ----------------

TEST_F(EditTest, OpensWavMonoAndStereoAtFileRate) {
  struct Case {
    int ch, rate;
    bool pcm16;
  } cases[] = {{1, 44100, false}, {2, 48000, false}, {1, 48000, true}, {2, 44100, true}};
  int k = 0;
  for (const auto& cs : cases) {
    const Planes src = sine(cs.ch, 12345, cs.rate);
    EditBuffer b;
    ASSERT_EQ(b.open(writeWav("w" + std::to_string(k++) + ".wav", cs.rate, src, cs.pcm16)), 0);
    EXPECT_EQ(b.rate(), cs.rate);
    EXPECT_EQ(b.channels(), cs.ch);
    EXPECT_EQ(b.length(), 12345);
    for (int c = 0; c < cs.ch; ++c) EXPECT_NEAR(b.channel(c)[100], src[c][100], cs.pcm16 ? 1e-4 : 0.0);
  }
}

TEST_F(EditTest, OpensFlacMonoAndStereo) {
  for (int ch = 1; ch <= 2; ++ch) {
    std::vector<std::vector<int16_t>> p(static_cast<size_t>(ch), std::vector<int16_t>(10000));
    for (int c = 0; c < ch; ++c)
      for (int i = 0; i < 10000; ++i) p[c][i] = static_cast<int16_t>((i * 37 + c * 1000) % 20000 - 10000);
    const fs::path path = dir_ / ("f" + std::to_string(ch) + ".flac");
    writeFlac(path, ch == 1 ? 44100 : 48000, p);
    EditBuffer b;
    ASSERT_EQ(b.open(path.string()), 0) << ch;
    EXPECT_EQ(b.rate(), ch == 1 ? 44100 : 48000);
    EXPECT_EQ(b.channels(), ch);
    ASSERT_EQ(b.length(), 10000);
    for (int c = 0; c < ch; ++c) EXPECT_NEAR(b.channel(c)[1234], p[c][1234] / 32768.f, 1e-6);
  }
}

TEST_F(EditTest, OpensMp3) {
  // MPEG-1 Layer III, 128 kb/s, 44.1 kHz, mono, zeroed side info: 10 silent frames.
  const fs::path path = dir_ / "s.mp3";
  std::vector<uint8_t> bytes;
  for (int f = 0; f < 10; ++f) {
    std::vector<uint8_t> fr(417, 0);
    fr[0] = 0xFF;
    fr[1] = 0xFB;
    fr[2] = 0x90;
    fr[3] = 0xC0;
    bytes.insert(bytes.end(), fr.begin(), fr.end());
  }
  std::ofstream(path, std::ios::binary).write(reinterpret_cast<const char*>(bytes.data()),
                                              static_cast<std::streamsize>(bytes.size()));
  EditBuffer b;
  ASSERT_EQ(b.open(path.string()), 0);
  EXPECT_EQ(b.rate(), 44100);
  EXPECT_EQ(b.channels(), 1);
  EXPECT_GT(b.length(), 0);
  EXPECT_TRUE(finite(b));
}

TEST_F(EditTest, UnreadableAndTooLongRefused) {
  EditBuffer b;
  EXPECT_EQ(b.open((dir_ / "missing.wav").string()), -1);
  std::ofstream(dir_ / "x.txt") << "hi";
  EXPECT_EQ(b.open((dir_ / "x.txt").string()), -1);
  // 30 min + 1 s at 8 kHz mono 16-bit.
  const Planes p = dc(1, 8000 * (30 * 60 + 1), 0.f);
  EXPECT_EQ(b.open(writeWav("long.wav", 8000, p, true)), -2);
  const Planes q = dc(1, 8000 * 30 * 60, 0.f);  // exactly 30 min is allowed
  EXPECT_EQ(b.open(writeWav("ok.wav", 8000, q, true)), 0);
}

// ---------------- peaks ----------------

TEST_F(EditTest, PeaksPerBinPerChannel) {
  EditBuffer b;
  Planes p(2, std::vector<float>(8));
  for (int i = 0; i < 8; ++i) {
    p[0][i] = static_cast<float>(i) / 8.f;   // ramp
    p[1][i] = (i % 2) ? -0.5f : 0.25f;        // alternating
  }
  b.setForTest(48000, p);
  float out[4 * 2 * 2];
  ASSERT_EQ(b.peaks(0, 8, out, 4), 4);
  for (int bin = 0; bin < 4; ++bin) {
    EXPECT_FLOAT_EQ(out[(bin * 2 + 0) * 2 + 0], (2 * bin) / 8.f);
    EXPECT_FLOAT_EQ(out[(bin * 2 + 0) * 2 + 1], (2 * bin + 1) / 8.f);
    EXPECT_FLOAT_EQ(out[(bin * 2 + 1) * 2 + 0], -0.5f);
    EXPECT_FLOAT_EQ(out[(bin * 2 + 1) * 2 + 1], 0.25f);
  }
  // More bins than frames: each bin shows the frame under it.
  float many[16 * 2 * 2];
  ASSERT_EQ(b.peaks(4, 8, many, 16), 16);
  EXPECT_FLOAT_EQ(many[0], 4 / 8.f);
  EXPECT_FLOAT_EQ(many[1], 4 / 8.f);
  EXPECT_FLOAT_EQ(many[15 * 4], 7 / 8.f);
  EXPECT_EQ(b.peaks(0, 9, out, 4), -1);
  EXPECT_EQ(b.peaks(3, 3, out, 4), -1);
  EXPECT_EQ(b.peaks(0, 8, out, 0), -1);
  EXPECT_EQ(b.peaks(0, 8, nullptr, 4), -1);
}

// ---------------- operations ----------------

TEST_F(EditTest, NormalizeOneGainForBothChannels) {
  EditBuffer b;
  Planes p = sine(2, 4800, 48000);
  for (auto& v : p[0]) v *= 1.0f;   // peak ~0.5
  for (auto& v : p[1]) v *= 0.5f;   // peak ~0.25
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kNormalize, 0, 4800, 0.f), 0);
  float pk0 = 0, pk1 = 0, src0 = 0;
  for (int i = 0; i < 4800; ++i) {
    pk0 = std::max(pk0, std::fabs(b.channel(0)[i]));
    pk1 = std::max(pk1, std::fabs(b.channel(1)[i]));
    src0 = std::max(src0, std::fabs(p[0][i]));
  }
  const float ceil = static_cast<float>(std::pow(10.0, -0.1 / 20.0));
  EXPECT_NEAR(pk0, ceil, 1e-6);
  EXPECT_NEAR(b.channel(1)[123] / p[1][123], b.channel(0)[123] / p[0][123], 1e-5);
  EXPECT_NEAR(b.channel(0)[123] / p[0][123], ceil / src0, 1e-5);
  // Silence stays silence (no NaN).
  b.setForTest(48000, dc(2, 100, 0.f));
  ASSERT_EQ(b.apply(EditBuffer::kNormalize, 0, 100, 0.f), 0);
  EXPECT_TRUE(finite(b));
  EXPECT_EQ(b.channel(0)[50], 0.f);
}

TEST_F(EditTest, EqualPowerFades) {
  EditBuffer b;
  b.setForTest(48000, dc(2, 301));
  ASSERT_EQ(b.apply(EditBuffer::kFadeIn, 100, 201, 0.f), 0);  // 101 frames, midpoint 150
  EXPECT_EQ(b.channel(0)[99], 1.f);
  EXPECT_NEAR(b.channel(0)[100], 0.f, 1e-7);
  EXPECT_NEAR(b.channel(0)[200], 1.f, 1e-7);
  EXPECT_NEAR(20 * std::log10(b.channel(0)[150]), -3.0103, 1e-3);
  EXPECT_EQ(b.channel(0)[150], b.channel(1)[150]);
  b.setForTest(48000, dc(1, 101));
  ASSERT_EQ(b.apply(EditBuffer::kFadeOut, 0, 101, 0.f), 0);
  EXPECT_NEAR(b.channel(0)[0], 1.f, 1e-7);
  EXPECT_NEAR(b.channel(0)[100], 0.f, 1e-7);
  EXPECT_NEAR(b.channel(0)[50], std::sqrt(0.5f), 1e-6);
}

TEST_F(EditTest, ReverseAndGain) {
  EditBuffer b;
  Planes p = noise(2, 1000);
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kReverse, 100, 200, 0.f), 0);
  for (int i = 0; i < 100; ++i) EXPECT_EQ(b.channel(1)[100 + i], p[1][199 - i]);
  EXPECT_EQ(b.channel(0)[99], p[0][99]);
  EXPECT_EQ(b.channel(0)[200], p[0][200]);
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 6.f), 0);
  EXPECT_NEAR(b.channel(0)[10], p[0][10] * 1.9952623f, 1e-6);
  EXPECT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 24.5f), -1);
  EXPECT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, NAN), -1);
  EXPECT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, -24.f), 0);
}

TEST_F(EditTest, SilenceWithEdgeCrossfades) {
  EditBuffer b;
  b.setForTest(48000, dc(2, 2000));
  ASSERT_EQ(b.apply(EditBuffer::kSilence, 500, 1500, 0.f), 0);
  const int x = 96;  // 2 ms at 48 kHz
  EXPECT_EQ(b.channel(0)[499], 1.f);
  EXPECT_EQ(b.channel(0)[1500], 1.f);
  EXPECT_GT(b.channel(0)[500], 0.99f);
  EXPECT_LT(b.channel(0)[500 + x - 1], 0.01f);
  EXPECT_EQ(b.channel(0)[500 + x], 0.f);
  EXPECT_EQ(b.channel(1)[1000], 0.f);
  EXPECT_EQ(b.channel(0)[1500 - x - 1], 0.f);
  EXPECT_GT(b.channel(0)[1499], 0.99f);
  for (int i = 500; i < 500 + x - 1; ++i) EXPECT_GE(b.channel(0)[i], b.channel(0)[i + 1]);
}

TEST_F(EditTest, DeleteShortensExactlyWithCrossfade) {
  EditBuffer b;
  const Planes p = noise(2, 10000);
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kDelete, 3000, 7000, 0.f), 0);
  ASSERT_EQ(b.length(), 6000);
  const int x = 96;
  for (int i = 0; i < 3000 - x; ++i) ASSERT_EQ(b.channel(0)[i], p[0][i]);
  for (int i = 3000; i < 6000; ++i) ASSERT_EQ(b.channel(1)[i], p[1][i + 4000]);
  for (int i = 0; i < x; ++i) {
    const double t = (i + 0.5) / x * kPi / 2;
    const double want = p[0][3000 - x + i] * std::cos(t) + p[0][7000 - x + i] * std::sin(t);
    ASSERT_NEAR(b.channel(0)[3000 - x + i], want, 1e-6);
  }
  EXPECT_EQ(b.apply(EditBuffer::kDelete, 0, 6000, 0.f), -1);  // nothing would be left
}

TEST_F(EditTest, CropKeepsSelection) {
  EditBuffer b;
  const Planes p = noise(2, 10000);
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kCrop, 2000, 5000, 0.f), 0);
  ASSERT_EQ(b.length(), 3000);
  for (int i = 96; i < 3000 - 96; ++i) ASSERT_EQ(b.channel(0)[i], p[0][i + 2000]);
  EXPECT_LT(std::fabs(b.channel(0)[0]), std::fabs(p[0][2000]) * 0.02f + 1e-7f);
  EXPECT_LT(std::fabs(b.channel(1)[2999]), std::fabs(p[1][4999]) * 0.02f + 1e-7f);
  // Crop at the file start: no fade at that edge.
  b.setForTest(48000, p);
  ASSERT_EQ(b.apply(EditBuffer::kCrop, 0, 5000, 0.f), 0);
  EXPECT_EQ(b.channel(0)[0], p[0][0]);
}

TEST_F(EditTest, UndoRedoBitIdentical) {
  EditBuffer b;
  const Planes p = noise(2, 20000);
  b.setForTest(44100, p);
  std::vector<Planes> states{p};
  const struct {
    int op;
    int64_t f, t;
    float param;
  } ops[] = {{EditBuffer::kNormalize, 0, 20000, 0},  {EditBuffer::kFadeIn, 100, 900, 0},
             {EditBuffer::kFadeOut, 1000, 3000, 0}, {EditBuffer::kReverse, 50, 15000, 0},
             {EditBuffer::kGainDb, 0, 20000, -7.5f}, {EditBuffer::kSilence, 400, 9000, 0},
             {EditBuffer::kDelete, 5000, 12000, 0},  {EditBuffer::kCrop, 1000, 9000, 0},
             {EditBuffer::kDelete, 0, 10, 0},        {EditBuffer::kDelete, 7980, 7990, 0}};
  for (const auto& o : ops) {
    ASSERT_EQ(b.apply(o.op, o.f, o.t, o.param), 0) << o.op;
    states.push_back(snapshot(b));
  }
  for (size_t i = states.size() - 1; i > 0; --i) {
    ASSERT_TRUE(b.canUndo());
    ASSERT_EQ(b.undo(), 0);
    ASSERT_TRUE(bitEqual(snapshot(b), states[i - 1])) << i;
  }
  EXPECT_FALSE(b.canUndo());
  EXPECT_EQ(b.undo(), -1);
  for (size_t i = 1; i < states.size(); ++i) {
    ASSERT_EQ(b.redo(), 0);
    ASSERT_TRUE(bitEqual(snapshot(b), states[i])) << i;
  }
  EXPECT_FALSE(b.canRedo());
  // A new edit after an undo clears redo.
  ASSERT_EQ(b.undo(), 0);
  ASSERT_EQ(b.apply(EditBuffer::kReverse, 0, 10, 0), 0);
  EXPECT_FALSE(b.canRedo());
}

TEST_F(EditTest, UndoStackBounded) {
  EditBuffer b;
  const Planes p = noise(1, 1000);
  b.setForTest(48000, p);
  for (int i = 0; i < 32; ++i) ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 1.f), 0);
  Planes after1 = p;
  {
    EditBuffer one;
    one.setForTest(48000, p);
    one.apply(EditBuffer::kGainDb, 0, 1000, 1.f);
    after1 = snapshot(one);
  }
  EXPECT_EQ(b.undoDepth(), 32u);
  ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 1.f), 0);  // 33rd drops the oldest
  EXPECT_EQ(b.undoDepth(), 32u);
  int n = 0;
  while (b.undo() == 0) ++n;
  EXPECT_EQ(n, 32);
  EXPECT_TRUE(bitEqual(snapshot(b), after1));  // the first edit can no longer be undone
}

TEST_F(EditTest, TinyAndEdgeSelectionsSafe) {
  for (int ch = 1; ch <= 2; ++ch) {
    for (int op = 0; op < EditBuffer::kOpCount; ++op) {
      const struct {
        int64_t f, t;
      } sel[] = {{0, 1}, {999, 1000}, {500, 501}, {0, 1000}, {0, 2}, {998, 1000}};
      for (const auto& s : sel) {
        EditBuffer b;
        b.setForTest(48000, noise(ch, 1000));
        const int r = b.apply(op, s.f, s.t, 3.f);
        if (op == EditBuffer::kDelete && s.t - s.f == 1000) {
          EXPECT_EQ(r, -1);
          continue;
        }
        ASSERT_EQ(r, 0) << op << " " << s.f;
        EXPECT_TRUE(finite(b)) << op << " " << s.f;
        const int64_t n = s.t - s.f;
        if (op == EditBuffer::kDelete) EXPECT_EQ(b.length(), 1000 - n);
        else if (op == EditBuffer::kCrop) EXPECT_EQ(b.length(), n);
        else EXPECT_EQ(b.length(), 1000);
        ASSERT_EQ(b.undo(), 0);
        EXPECT_EQ(b.length(), 1000);
      }
    }
  }
}

TEST_F(EditTest, BadRangesRefused) {
  EditBuffer b;
  const Planes p = noise(2, 1000);
  b.setForTest(48000, p);
  for (int op = 0; op < EditBuffer::kOpCount; ++op) {
    EXPECT_EQ(b.apply(op, -1, 10, 0), -1);
    EXPECT_EQ(b.apply(op, 0, 1001, 0), -1);
    EXPECT_EQ(b.apply(op, 10, 10, 0), -1);
    EXPECT_EQ(b.apply(op, 20, 10, 0), -1);
  }
  EXPECT_EQ(b.apply(8, 0, 10, 0), -1);
  EXPECT_EQ(b.apply(-1, 0, 10, 0), -1);
  EXPECT_FALSE(b.canUndo());
  EXPECT_TRUE(bitEqual(snapshot(b), p));
}

TEST_F(EditTest, SaveReopenEqualsBuffer) {
  for (int ch = 1; ch <= 2; ++ch) {
    EditBuffer b;
    b.setForTest(44100, noise(ch, 100000, 3));
    ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 100000, 3.f), 0);
    const fs::path out = dir_ / ("out" + std::to_string(ch) + ".wav");
    std::ofstream(out) << "old";  // replaced atomically
    ASSERT_EQ(b.save(out), 0);
    EXPECT_FALSE(fs::exists(out.string() + ".tmp"));
    const auto w = wavtest::read(out);
    ASSERT_TRUE(w.ok);
    EXPECT_EQ(w.format, 3);
    EXPECT_EQ(w.channels, ch);
    EXPECT_EQ(w.sampleRate, 44100u);
    EditBuffer r;
    ASSERT_EQ(r.open(out.string()), 0);
    EXPECT_TRUE(bitEqual(snapshot(r), snapshot(b)));
  }
  EditBuffer b;
  b.setForTest(48000, noise(2, 100));
  EXPECT_EQ(b.save(dir_ / "no_such_dir" / "x.wav"), -1);
}

TEST_F(EditTest, TenMinuteStereoNormalizeUnderOneSecond) {
  EditBuffer b;
  b.setForTest(48000, sine(2, int64_t{48000} * 600, 48000));
  const auto t0 = std::chrono::steady_clock::now();
  ASSERT_EQ(b.apply(EditBuffer::kNormalize, 0, b.length(), 0), 0);
  const double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
#ifdef NDEBUG
  const double limit = 1.0;  // Release: the plan's bound
#else
  const double limit = 10.0;  // unoptimised builds / loaded machines
#endif
  EXPECT_LT(s, limit) << "normalize took " << s << " s";
  std::printf("normalize: %.3f s\n", s);
}

// ---------------- engine / C API ----------------

TEST_F(EditTest, CApiOpenInfoApplyUndoSaveClose) {
  MusianEngine* e = musian_create(48000);
  ASSERT_NE(e, nullptr);
  const Planes p = sine(1, 4410, 44100);
  const std::string path = writeWav("in.wav", 44100, p);
  EXPECT_EQ(musian_edit_open(e, (dir_ / "nope.wav").string().c_str()), -1);
  const int h = musian_edit_open(e, path.c_str());
  ASSERT_GT(h, 0);
  int rate = 0, chans = 0;
  ASSERT_EQ(musian_edit_info(e, h, &rate, &chans), 0);
  EXPECT_EQ(rate, 44100);
  EXPECT_EQ(chans, 1);
  EXPECT_EQ(musian_edit_length(e, h), 4410);
  float pk[2 * 10];
  EXPECT_EQ(musian_edit_peaks(e, h, 0, 4410, pk, 10), 10);
  EXPECT_EQ(musian_edit_can_undo(e, h), 0);
  EXPECT_EQ(musian_edit_apply(e, h, 6, 0, 410, 0.f), 0);
  EXPECT_EQ(musian_edit_length(e, h), 4000);
  EXPECT_EQ(musian_edit_can_undo(e, h), 1);
  EXPECT_EQ(musian_edit_undo(e, h), 0);
  EXPECT_EQ(musian_edit_can_redo(e, h), 1);
  EXPECT_EQ(musian_edit_redo(e, h), 0);
  EXPECT_EQ(musian_edit_apply(e, h, 0, 0, 5000, 0.f), -1);
  const std::string out = (dir_ / "saved.wav").string();
  EXPECT_EQ(musian_edit_save(e, h, out.c_str()), 0);
  const int h2 = musian_edit_open(e, out.c_str());
  ASSERT_GT(h2, h);
  EXPECT_EQ(musian_edit_length(e, h2), 4000);
  EXPECT_EQ(musian_edit_close(e, h), 0);
  EXPECT_EQ(musian_edit_close(e, h), -1);
  EXPECT_EQ(musian_edit_length(e, h), -1);
  EXPECT_EQ(musian_edit_apply(e, h, 0, 0, 10, 0.f), -1);
  EXPECT_EQ(musian_edit_undo(e, h), -1);
  EXPECT_EQ(musian_edit_can_undo(e, h), -1);
  musian_destroy(e);  // h2 still open: freed with the engine
}

TEST_F(EditTest, CloseFreesBuffer) {
  musian::Engine eng(48000);
  const std::string path = writeWav("c.wav", 48000, noise(2, 5000));
  const int a = eng.editOpen(path), b = eng.editOpen(path);
  ASSERT_GT(a, 0);
  ASSERT_GT(b, a);
  EXPECT_EQ(eng.editOpenCountForTest(), 2u);
  ASSERT_EQ(eng.editApply(a, EditBuffer::kGainDb, 0, 5000, 2.f), 0);
  EXPECT_EQ(eng.editUndoDepthForTest(a), 1u);
  EXPECT_EQ(eng.editUndoDepthForTest(b), 0u);  // independent buffers
  EXPECT_EQ(eng.editClose(a), 0);
  EXPECT_EQ(eng.editOpenCountForTest(), 1u);
  EXPECT_EQ(eng.editClose(b), 0);
  EXPECT_EQ(eng.editOpenCountForTest(), 0u);
}

TEST_F(EditTest, PreviewRendersSelectionOnMasterAndLoops) {
  MusianEngine* e = musian_create(48000);
  ASSERT_NE(e, nullptr);
  Planes p(2, std::vector<float>(1000));
  for (int i = 0; i < 1000; ++i) {
    p[0][i] = static_cast<float>(i) / 2000.f;
    p[1][i] = -static_cast<float>(i) / 2000.f;
  }
  const int h = musian_edit_open(e, writeWav("p.wav", 48000, p).c_str());
  ASSERT_GT(h, 0);
  EXPECT_EQ(musian_edit_preview(e, h, 0, 2000, 0), -1);
  EXPECT_EQ(musian_edit_preview(e, 99, 0, 10, 0), -1);
  ASSERT_EQ(musian_edit_preview(e, h, 100, 200, 0), 0);
  std::vector<float> out(2 * 64);
  musian_render_offline(e, out.data(), 64);
  for (int i = 0; i < 64; ++i) {
    ASSERT_NEAR(out[2 * i], p[0][100 + i], 1e-5) << i;
    ASSERT_NEAR(out[2 * i + 1], p[1][100 + i], 1e-5) << i;
  }
  EXPECT_EQ(musian_edit_preview_pos(e), 164);
  musian_render_offline(e, out.data(), 64);  // 36 more frames, then silence
  EXPECT_NEAR(out[2 * 35], p[0][199], 1e-5);
  EXPECT_EQ(out[2 * 40], 0.f);
  EXPECT_EQ(musian_edit_preview_pos(e), -1);

  ASSERT_EQ(musian_edit_preview(e, h, 100, 200, 1), 0);
  std::vector<float> big(2 * 256);
  musian_render_offline(e, big.data(), 256);
  EXPECT_NEAR(big[2 * 100], p[0][100], 1e-5);  // wrapped
  EXPECT_NEAR(big[2 * 250], p[0][150], 1e-5);
  EXPECT_EQ(musian_edit_preview_pos(e), 156);
  ASSERT_EQ(musian_edit_preview_stop(e), 0);
  musian_render_offline(e, big.data(), 256);
  EXPECT_EQ(big[0], 0.f);
  EXPECT_EQ(musian_edit_preview_pos(e), -1);
  // The preview owns a copy: closing the editor while previewing is safe.
  ASSERT_EQ(musian_edit_preview(e, h, 0, 1000, 1), 0);
  ASSERT_EQ(musian_edit_close(e, h), 0);
  musian_render_offline(e, big.data(), 256);
  EXPECT_NEAR(big[2 * 10], p[0][10], 1e-5);
  musian_destroy(e);
}

TEST_F(EditTest, PreviewResamplesToEngineRate) {
  MusianEngine* e = musian_create(48000);
  ASSERT_NE(e, nullptr);
  const int h = musian_edit_open(e, writeWav("r.wav", 24000, dc(1, 1000, 0.25f)).c_str());
  ASSERT_GT(h, 0);
  ASSERT_EQ(musian_edit_preview(e, h, 0, 100, 0), 0);  // 100 frames at 24 kHz = 200 at 48 kHz
  std::vector<float> out(2 * 256);
  musian_render_offline(e, out.data(), 256);
  EXPECT_NEAR(out[2 * 190], 0.25f, 1e-5);
  EXPECT_NEAR(out[2 * 190 + 1], 0.25f, 1e-5);
  EXPECT_EQ(out[2 * 210], 0.f);
  musian_destroy(e);
}

TEST_F(EditTest, PreviewStopsTransport) {
  MusianEngine* e = musian_create(48000);
  ASSERT_NE(e, nullptr);
  std::vector<float> out(2 * 256);
  musian_play(e);
  musian_render_offline(e, out.data(), 256);
  const int64_t pos = musian_position(e);
  EXPECT_GT(pos, 0);
  const int h = musian_edit_open(e, writeWav("t.wav", 48000, dc(2, 1000, 0.1f)).c_str());
  ASSERT_EQ(musian_edit_preview(e, h, 0, 1000, 1), 0);
  musian_render_offline(e, out.data(), 256);
  musian_render_offline(e, out.data(), 256);
  EXPECT_LE(musian_position(e), pos);  // stopped (Stop may rewind)
  const int64_t p2 = musian_position(e);
  musian_render_offline(e, out.data(), 256);
  EXPECT_EQ(musian_position(e), p2);
  musian_destroy(e);
}

// ---------------- review fixes ----------------

TEST_F(EditTest, AllocationFailureLeavesBufferAndHistoryUnchanged) {
  const struct {
    int op;
    int64_t f, t;
  } ops[] = {{EditBuffer::kDelete, 3000, 7000}, {EditBuffer::kCrop, 2000, 5000}, {EditBuffer::kGainDb, 0, 10000},
             {EditBuffer::kSilence, 100, 900}};
  for (const auto& o : ops) {
    EditBuffer b;
    b.setForTest(48000, noise(2, 10000));
    ASSERT_EQ(b.apply(EditBuffer::kReverse, 0, 50, 0), 0);  // one step of history
    const Planes before = snapshot(b);
    // apply: fail at every checkpoint until it succeeds.
    int k = 1;
    for (;; ++k) {
      b.failAllocForTest(k);
      const int r = b.apply(o.op, o.f, o.t, 2.f);
      b.failAllocForTest(0);
      if (r == 0) break;
      ASSERT_EQ(r, -4) << o.op << " k=" << k;
      ASSERT_TRUE(bitEqual(snapshot(b), before)) << o.op << " k=" << k;
      ASSERT_EQ(b.undoDepth(), 1u);
      ASSERT_EQ(b.channel(0).size(), b.channel(1).size());
      ASSERT_LT(k, 50);
    }
    EXPECT_GT(k, 1);
    const Planes after = snapshot(b);
    // undo under failures, then redo under failures.
    for (k = 1;; ++k) {
      b.failAllocForTest(k);
      const int r = b.undo();
      b.failAllocForTest(0);
      if (r == 0) break;
      ASSERT_EQ(r, -4);
      ASSERT_TRUE(bitEqual(snapshot(b), after)) << "undo k=" << k;
      ASSERT_EQ(b.undoDepth(), 2u);
      ASSERT_FALSE(b.canRedo());
      ASSERT_LT(k, 50);
    }
    ASSERT_TRUE(bitEqual(snapshot(b), before));
    for (k = 1;; ++k) {
      b.failAllocForTest(k);
      const int r = b.redo();
      b.failAllocForTest(0);
      if (r == 0) break;
      ASSERT_EQ(r, -4);
      ASSERT_TRUE(bitEqual(snapshot(b), before)) << "redo k=" << k;
      ASSERT_TRUE(b.canRedo());
      ASSERT_EQ(b.undoDepth(), 1u);
      ASSERT_LT(k, 50);
    }
    ASSERT_TRUE(bitEqual(snapshot(b), after));
  }
}

TEST_F(EditTest, UndoByteCapDropsOldestKeepsNewest) {
  EditBuffer b;
  b.setForTest(48000, noise(1, 1000));
  // A gain step over 1000 mono frames holds the 1000 replaced floats = 4000 bytes.
  b.setMaxUndoBytesForTest(10000);
  for (int i = 0; i < 5; ++i) ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 1.f), 0);
  EXPECT_EQ(b.undoDepth(), 2u);
  EXPECT_LE(b.undoBytes(), 10000u);
  b.setMaxUndoBytesForTest(100);  // smaller than one step: even the newest is dropped
  ASSERT_EQ(b.apply(EditBuffer::kGainDb, 0, 1000, 1.f), 0);
  EXPECT_EQ(b.undoDepth(), 0u);
  EXPECT_FALSE(b.canUndo());
  EXPECT_EQ(b.undoBytes(), 0u);
  EXPECT_EQ(b.undo(), -1);
}

TEST_F(EditTest, SharedSnapshotIsCopyOnWrite) {
  EditBuffer b;
  b.setForTest(48000, noise(2, 1000));
  const auto before = b.channel(0);
  auto snap = b.shared();  // what a preview holds: no copy
  EXPECT_EQ(&snap->data[0], &b.channel(0));
  ASSERT_EQ(b.apply(EditBuffer::kSilence, 0, 1000, 0), 0);  // clones once, snapshot untouched
  EXPECT_EQ(snap->data[0], before);
  EXPECT_NE(&snap->data[0], &b.channel(0));
  EXPECT_EQ(b.channel(0)[500], 0.f);
  snap.reset();
  const float* p = b.channel(0).data();
  ASSERT_EQ(b.apply(EditBuffer::kSilence, 100, 900, 0), 0);  // unshared: edits in place
  EXPECT_EQ(b.channel(0).data(), p);
}

TEST_F(EditTest, PreviewSharesTheEditBuffer) {
  musian::Engine eng(48000);
  const int h = eng.editOpen(writeWav("share.wav", 48000, noise(2, 48000 * 60)));
  ASSERT_GT(h, 0);
  ASSERT_EQ(eng.editPreview(h, 1000, 48000 * 60, true), 0);
  EXPECT_TRUE(eng.editPreviewSharesForTest(h));  // no per-preview copy of the selection
  std::vector<float> out(2 * 256);
  eng.renderOffline(out.data(), 256);
  EXPECT_GE(eng.editPreviewPos(), 1000);
  eng.editPreviewStop();
}

TEST_F(EditTest, PlayStopsThePreview) {
  musian::Engine eng(48000);
  const int h = eng.editOpen(writeWav("pp.wav", 48000, noise(2, 48000)));
  ASSERT_GT(h, 0);
  ASSERT_EQ(eng.editPreview(h, 0, 48000, true), 0);
  std::vector<float> out(2 * 256);
  eng.renderOffline(out.data(), 256);
  ASSERT_GE(eng.editPreviewPos(), 0);
  eng.play();
  eng.renderOffline(out.data(), 256);
  eng.renderOffline(out.data(), 256);
  EXPECT_EQ(eng.editPreviewPos(), -1);
}

TEST_F(EditTest, PreviewPosAtPublishAndCopiesFreedPromptly) {
  musian::Engine eng(48000);
  const int h = eng.editOpen(writeWav("q.wav", 48000, noise(2, 1000)));
  ASSERT_GT(h, 0);
  ASSERT_EQ(eng.editPreview(h, 300, 400, false), 0);
  EXPECT_EQ(eng.editPreviewPos(), 300);  // before any block
  std::vector<float> out(2 * 256);
  eng.renderOffline(out.data(), 256);  // plays out and ends
  EXPECT_EQ(eng.editPreviewPos(), -1);  // also frees the ended voice
  EXPECT_EQ(eng.editPreviewHeldForTest(), 0u);
  ASSERT_EQ(eng.editPreview(h, 0, 1000, true), 0);
  eng.renderOffline(out.data(), 256);
  EXPECT_EQ(eng.editPreviewHeldForTest(), 1u);
  ASSERT_EQ(eng.editPreviewStop(), 0);
  EXPECT_EQ(eng.editPreviewPos(), -1);
  eng.renderOffline(out.data(), 256);
  EXPECT_EQ(eng.editPreviewPos(), -1);
  EXPECT_EQ(eng.editPreviewHeldForTest(), 0u);  // loop copy and stop voice freed without an edit call
}
