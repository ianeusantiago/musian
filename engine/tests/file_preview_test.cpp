#include <gtest/gtest.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <thread>
#include <vector>

#include "core/file_preview.h"
#include "engine.h"
#include "io/audio_file.h"
#include "io/wav_writer.h"
#include "musian/musian_engine.h"
#include "test_dir.h"
#include "tiny_mp3.h"
#include "wav_test_util.h"

namespace fs = std::filesystem;
using musian::Engine;
using musian::ExportJob;
using musian::WavWriter;

namespace {
constexpr int kRate = 48000;
constexpr int kBlock = 480;
constexpr double kPi = 3.14159265358979323846;
constexpr int kFade = kRate / 200;  // 5 ms

fs::path dir() {
  const fs::path d = processTempDir() / "preview";
  fs::create_directories(d);
  return d;
}
std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
// Stereo float WAV: l(i), r(i).
template <class L, class R>
std::string wav(const fs::path& path, int rate, int64_t frames, L l, R r) {
  WavWriter w;
  EXPECT_TRUE(w.open(path, rate, 2, WavWriter::kFloat32));
  std::vector<float> a(4096), b(4096);
  for (int64_t i = 0; i < frames;) {
    const int n = static_cast<int>(std::min<int64_t>(4096, frames - i));
    for (int k = 0; k < n; ++k) {
      a[static_cast<size_t>(k)] = l(i + k);
      b[static_cast<size_t>(k)] = r(i + k);
    }
    EXPECT_TRUE(w.write(a.data(), b.data(), n));
    i += n;
  }
  EXPECT_TRUE(w.finish());
  return u8(path);
}
std::string sineWav(const std::string& name, double hz, double seconds, int rate = kRate, float amp = 0.5f) {
  const auto f = [=](int64_t i) { return amp * static_cast<float>(std::sin(2 * kPi * hz * static_cast<double>(i) / rate)); };
  return wav(dir() / name, rate, static_cast<int64_t>(seconds * rate), f, f);
}
std::string dcWav(const std::string& name, float l, float r, double seconds) {
  return wav(dir() / name, kRate, static_cast<int64_t>(seconds * kRate), [=](int64_t) { return l; },
             [=](int64_t) { return r; });
}
std::string rawFile(const std::string& name, const uint8_t* d, size_t n) {
  std::ofstream(dir() / name, std::ios::binary).write(reinterpret_cast<const char*>(d), static_cast<std::streamsize>(n));
  return u8(dir() / name);
}

struct Rig {
  Rig() : e(kRate, nullptr) {}
  // Renders `frames`, appending to l / r.
  void run(int frames, int block = kBlock) {
    std::vector<float> o(static_cast<size_t>(block) * 2);
    for (int done = 0; done < frames; done += block) {
      const int n = std::min(block, frames - done);
      e.renderOffline(o.data(), n);
      for (int i = 0; i < n; ++i) {
        l.push_back(o[static_cast<size_t>(i) * 2]);
        r.push_back(o[static_cast<size_t>(i) * 2 + 1]);
      }
    }
  }
  // Renders short blocks in real time until it sounds.
  bool untilSound(int timeoutMs = 10000) {
    const auto t0 = std::chrono::steady_clock::now();
    while (std::chrono::steady_clock::now() - t0 < std::chrono::milliseconds(timeoutMs)) {
      const size_t from = l.size();
      run(48);
      for (size_t i = from; i < l.size(); ++i)
        if (l[i] != 0.f || r[i] != 0.f) {
          l.erase(l.begin(), l.begin() + static_cast<std::ptrdiff_t>(from));
          r.erase(r.begin(), r.begin() + static_cast<std::ptrdiff_t>(from));
          return true;
        }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    return false;
  }
  double waitPos(double notThis, int timeoutMs = 10000) {
    const auto t0 = std::chrono::steady_clock::now();
    while (e.previewFilePos() == notThis && std::chrono::steady_clock::now() - t0 < std::chrono::milliseconds(timeoutMs)) {
      run(48);
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    return e.previewFilePos();
  }
  float peak(size_t a, size_t b) const {
    float p = 0;
    for (size_t i = a; i < std::min(b, l.size()); ++i) p = std::max(p, std::max(std::fabs(l[i]), std::fabs(r[i])));
    return p;
  }
  float step() const {  // largest jump between neighbouring frames
    float s = 0;
    for (size_t i = 1; i < l.size(); ++i) s = std::max(s, std::fabs(l[i] - l[i - 1]));
    return s;
  }
  void clear() {
    l.clear();
    r.clear();
  }
  Engine e;
  std::vector<float> l, r;
};

double freqOf(const std::vector<float>& s, size_t a, size_t b) {
  int n = 0;
  size_t first = 0, last = 0;
  for (size_t i = a + 1; i < std::min(b, s.size()); ++i)
    if (s[i - 1] < 0 && s[i] >= 0) {
      if (!n++) first = i;
      last = i;
    }
  return n < 2 ? 0 : (n - 1) * static_cast<double>(kRate) / static_cast<double>(last - first);
}
int waitExport(Engine& e) {
  const auto t0 = std::chrono::steady_clock::now();
  while (e.exportState() == ExportJob::kRunning && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(60))
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  return e.exportState();
}
}  // namespace

TEST(FilePreview, WavPitchLevelAndEndWithTransportStopped) {
  Rig g;
  ASSERT_EQ(g.e.previewFile(sineWav("a.wav", 1000, 0.5, 44100), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  EXPECT_GE(g.e.previewFilePos(), 0.0);
  g.run(kRate / 4);
  EXPECT_NEAR(freqOf(g.l, 0, g.l.size()), 1000.0, 3.0);
  EXPECT_NEAR(g.peak(2000, 10000), 0.5f, 0.01f);
  EXPECT_NEAR(g.e.previewFilePos(), 0.25, 0.02);
  EXPECT_EQ(g.e.position(), 0);  // the song did not move
  g.run(kRate / 2);
  EXPECT_EQ(g.e.previewFilePos(), -1.0);
  g.clear();
  g.run(kBlock);
  EXPECT_EQ(g.peak(0, kBlock), 0.f);
}

TEST(FilePreview, KeepsChannelsAndPlaysEveryFrame) {
  Rig g;
  ASSERT_EQ(g.e.previewFile(dcWav("lr.wav", 0.25f, -0.5f, 0.3), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  g.run(kRate / 2);
  int64_t n = 0;
  for (size_t i = 0; i < g.l.size(); ++i)
    if (g.l[i] != 0.f) {
      ++n;
      ASSERT_NEAR(g.l[i], 0.25f, 1e-6f);
      ASSERT_NEAR(g.r[i], -0.5f, 1e-6f);
    }
  EXPECT_EQ(n, static_cast<int64_t>(0.3 * kRate));
}

TEST(FilePreview, FlacAndMp3) {
  const auto r1 = musian::loadAudioFile(rawFile("t.mp3", kTinyMp3, sizeof(kTinyMp3)), kRate);
  ASSERT_TRUE(r1.buffer);
  float want = 0;
  for (size_t i = 4800; i < 14400; ++i) want = std::max(want, std::fabs(r1.buffer->data[0][i]));
  Rig g;
  ASSERT_EQ(g.e.previewFile(u8(dir() / "t.mp3"), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  g.run(kRate / 3);
  EXPECT_NEAR(freqOf(g.l, 3000, 14000), 1000.0, 5.0);
  EXPECT_NEAR(g.peak(4800, 14400), want, 0.02f);

  // FLAC, stereo, 44.1 kHz, 16-bit: one constant-subframe block per 4096 frames.
  std::vector<uint8_t> out = {'f', 'L', 'a', 'C', 0x80, 0, 0, 34, 0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0};
  const uint64_t total = 4096 * 4;
  const uint64_t packed = (uint64_t{44100} << 44) | (uint64_t{1} << 41) | (uint64_t{15} << 36) | total;
  for (int i = 7; i >= 0; --i) out.push_back(static_cast<uint8_t>(packed >> (8 * i)));
  out.insert(out.end(), 16, 0);
  const auto crc = [](const std::vector<uint8_t>& d, int bits, unsigned poly) {
    unsigned c = 0;
    for (uint8_t b : d) {
      c ^= static_cast<unsigned>(b) << (bits - 8);
      for (int k = 0; k < 8; ++k) c = (c >> (bits - 1)) & 1 ? (c << 1) ^ poly : c << 1;
      c &= (1u << bits) - 1;
    }
    return c;
  };
  for (uint8_t f = 0; f < 4; ++f) {
    std::vector<uint8_t> fr = {0xFF, 0xF8, 0xC0, 0x18, f};  // 4096 frames, rate of the file, 2 channels, 16 bits
    fr.push_back(static_cast<uint8_t>(crc(fr, 8, 0x07)));
    for (const int v : {8192, 16384}) {  // constant subframes: 0.25, 0.5
      fr.push_back(0);
      fr.push_back(static_cast<uint8_t>(v >> 8));
      fr.push_back(static_cast<uint8_t>(v));
    }
    const unsigned c = crc(fr, 16, 0x8005);
    fr.push_back(static_cast<uint8_t>(c >> 8));
    fr.push_back(static_cast<uint8_t>(c));
    out.insert(out.end(), fr.begin(), fr.end());
  }
  Rig h;
  ASSERT_EQ(h.e.previewFile(rawFile("t.flac", out.data(), out.size()), 1.f), 0);
  ASSERT_TRUE(h.untilSound());
  h.run(kRate / 5);
  EXPECT_NEAR(h.l[4800], 0.25f, 1e-3f);
  EXPECT_NEAR(h.r[4800], 0.5f, 1e-3f);
}

TEST(FilePreview, AccentedAndUnicodePaths) {
  const fs::path d = dir() / fs::path(u8"Gravações — ドラム");
  fs::create_directories(d);
  const std::string p = wav(d / fs::path(u8"caixa ção.wav"), kRate, 9600, [](int64_t) { return 0.5f; },
                            [](int64_t) { return 0.5f; });
  Rig g;
  ASSERT_EQ(g.e.previewFile(p, 1.f), 0);
  EXPECT_TRUE(g.untilSound());
  // The loader behind clips and channels takes the same UTF-8 paths.
  EXPECT_TRUE(musian::loadAudioFile(p, kRate).buffer);
  EXPECT_GT(g.e.addChannel(p), 0);
}

TEST(FilePreview, GainAndMasterLevelButNotMasterEffects) {
  Rig g;
  g.e.setMasterVolume(0.5f);
  ASSERT_EQ(g.e.setInsertVolume(0, 0.5f), 0);
  ASSERT_EQ(g.e.setInsertEq(0, 1, 1000.f, 18.f), 0);  // an EQ on Master
  g.run(4800);
  ASSERT_EQ(g.e.previewFile(sineWav("g.wav", 1000, 2), 0.5f), 0);
  ASSERT_TRUE(g.untilSound());
  g.clear();
  g.run(4800);
  EXPECT_NEAR(g.peak(0, 4800), 0.5f * 0.5f * 0.5f * 0.5f, 0.002f);
  EXPECT_EQ(g.e.previewFileGain(1.f), 0);  // the knob while it plays, no jump
  g.clear();
  g.run(4800);
  EXPECT_NEAR(g.peak(2400, 4800), 0.125f, 0.002f);
  EXPECT_LT(g.step(), 0.02f);
  g.e.setInsertMute(0, true);
  g.run(4800);
  g.clear();
  g.run(4800);
  EXPECT_EQ(g.peak(0, 4800), 0.f);
}

TEST(FilePreview, StopFades) {
  Rig g;
  ASSERT_EQ(g.e.previewFile(dcWav("dc.wav", 0.5f, 0.5f, 2), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  g.run(kBlock);
  g.clear();
  g.run(1);
  EXPECT_EQ(g.e.previewFileStop(), 0);
  EXPECT_EQ(g.e.previewFilePos(), -1.0);
  g.run(kFade * 2, 7);
  EXPECT_LT(g.step(), 0.5f / kFade * 1.5f);
  EXPECT_GT(g.l[kFade / 2], 0.2f);
  EXPECT_EQ(g.l[kFade + 8], 0.f);
}

TEST(FilePreview, NewClickReplacesOldWithoutClick) {
  Rig g;
  ASSERT_EQ(g.e.previewFile(dcWav("dcl.wav", 0.5f, 0.f, 5), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  g.run(kBlock);
  g.clear();
  ASSERT_EQ(g.e.previewFile(dcWav("dcr.wav", 0.f, 0.25f, 5), 1.f), 0);
  const auto t0 = std::chrono::steady_clock::now();
  while ((g.r.empty() || g.r.back() == 0.f) && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(10)) {
    g.run(48);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  g.run(kBlock);
  EXPECT_LT(g.step(), 0.5f / kFade * 1.5f);
  EXPECT_EQ(g.l.back(), 0.f);
  EXPECT_NEAR(g.r.back(), 0.25f, 1e-6f);
}

TEST(FilePreview, FastClicksOnlyTheLastPlaysAndNothingLeaks) {
  const std::string a = dcWav("many_a.wav", 0.5f, 0.f, 1), b = dcWav("many_b.wav", 0.f, 0.25f, 1);
  Rig g;
  for (int i = 0; i < 200; ++i) {
    ASSERT_EQ(g.e.previewFile(a, 1.f), 0);
    if (i % 3 == 0) g.run(kBlock);
  }
  ASSERT_EQ(g.e.previewFile(b, 1.f), 0);
  const auto t0 = std::chrono::steady_clock::now();
  while ((g.r.empty() || g.r.back() == 0.f) && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(10)) {
    g.run(48);
    g.e.previewFilePos();  // the UI's poll starts what waited for a free worker
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  g.run(kBlock);
  EXPECT_EQ(g.l.back(), 0.f);
  EXPECT_NEAR(g.r.back(), 0.25f, 1e-6f);
  g.e.previewFileStop();
  for (int i = 0; i < 2000 && g.e.previewFileHeldForTest() > 0; ++i) {
    g.run(kBlock);
    g.e.previewFilePos();  // the UI's poll frees what is finished
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  EXPECT_EQ(g.e.previewFileHeldForTest(), 0u);
}

TEST(FilePreview, WithoutRenderingBuffersStayBounded) {
  const std::string a = dcWav("idle.wav", 0.5f, 0.f, 1);
  Rig g;
  for (int i = 0; i < 100; ++i) ASSERT_EQ(g.e.previewFile(a, 1.f), 0);
  for (int i = 0; i < 2000 && g.e.previewFileHeldForTest() > 1; ++i) {
    g.e.previewFilePos();
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  EXPECT_LE(g.e.previewFileHeldForTest(), 1u);
}

TEST(FilePreview, BadFilesReported) {
  Rig g;
  EXPECT_EQ(g.e.previewFile("", 1.f), -1);
  ASSERT_EQ(g.e.previewFile(u8(dir() / "missing.wav"), 1.f), 0);
  EXPECT_EQ(g.waitPos(0.0), -2.0);
  const uint8_t junk[] = {'n', 'o', 't', ' ', 'a', 'u', 'd', 'i', 'o', '.', '.', '.', '.', '.', '.', '.'};
  ASSERT_EQ(g.e.previewFile(rawFile("x.txt", junk, sizeof(junk)), 1.f), 0);
  EXPECT_EQ(g.waitPos(0.0), -3.0);
  ASSERT_EQ(g.e.previewFile(rawFile("x.wav", junk, sizeof(junk)), 1.f), 0);
  EXPECT_EQ(g.waitPos(0.0), -4.0);
  ASSERT_EQ(g.e.previewFile(rawFile("x.mp3", junk, sizeof(junk)), 1.f), 0);
  EXPECT_EQ(g.waitPos(0.0), -4.0);
  ASSERT_EQ(g.e.previewFile(dcWav("ok.wav", 0.5f, 0.5f, 0.2), 1.f), 0);  // and it recovers
  EXPECT_TRUE(g.untilSound());
}

TEST(FilePreview, LongFileStartsFastAndPlaysOnWithSmallBuffer) {
  // 6 min stereo float: 138 MB if it were loaded whole.
  const fs::path p = dir() / "long.wav";
  {
    WavWriter w;
    ASSERT_TRUE(w.open(p, kRate, 2, WavWriter::kFloat32));
    std::vector<float> a(kRate, 0.25f);
    for (int s = 0; s < 360; ++s) ASSERT_TRUE(w.write(a.data(), a.data(), kRate));
    ASSERT_TRUE(w.finish());
  }
  Rig g;
  const auto t0 = std::chrono::steady_clock::now();
  ASSERT_EQ(g.e.previewFile(u8(p), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  EXPECT_LT(std::chrono::steady_clock::now() - t0, std::chrono::milliseconds(1500));
  EXPECT_LT(g.e.previewFileBytesForTest(), size_t{8} << 20);
  g.clear();
  for (int i = 0; i < 300; ++i) {  // 3 s, faster than real time but fed
    g.run(kBlock);
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
  EXPECT_NEAR(g.peak(0, g.l.size()), 0.25f, 1e-6f);
  EXPECT_LT(g.step(), 0.25f / kFade * 1.5f);  // even if starved: a fade, not a click
  g.e.previewFileStop();
  for (int i = 0; i < 2000 && g.e.previewFileHeldForTest() > 0; ++i) {
    g.run(kBlock);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
    g.e.previewFilePos();
  }
  std::error_code ec;
  EXPECT_TRUE(fs::remove(p, ec));  // closed
}

TEST(FilePreview, NeverInAnExport) {
  const std::string s = dcWav("exp.wav", 0.5f, 0.5f, 5);
  Rig g;
  const int ch = g.e.addChannel(sineWav("hit.wav", 440, 0.2));
  ASSERT_GT(ch, 0);
  ASSERT_EQ(g.e.setStep(ch, 0, true), 0);
  const auto render = [&](const std::string& name) {
    EXPECT_EQ(g.e.exportStart(u8(dir() / name), 2, 2, 1, 1, false), 0);
    EXPECT_NE(g.e.previewFile(s, 1.f), 0);  // refused while it runs
    EXPECT_EQ(waitExport(g.e), ExportJob::kDone);
    return wavtest::read(dir() / name);
  };
  const auto a = render("clean.wav");
  ASSERT_EQ(g.e.previewFile(s, 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  const auto b = render("while.wav");
  ASSERT_TRUE(a.ok && b.ok);
  EXPECT_EQ(a.bytes, b.bytes);
  EXPECT_EQ(g.e.previewFilePos(), -1.0);
  g.clear();
  g.run(4800);
  EXPECT_EQ(g.peak(0, 4800), 0.f);  // and it does not come back
}

TEST(FilePreview, FadesOutWhenAnExportBegins) {
  Rig g;
  const int ch = g.e.addChannel(sineWav("hit2.wav", 440, 0.2));
  ASSERT_EQ(g.e.setStep(ch, 0, true), 0);
  ASSERT_EQ(g.e.previewFile(dcWav("exf.wav", 0.5f, 0.5f, 60), 1.f), 0);
  ASSERT_TRUE(g.untilSound());
  g.run(kBlock);
  g.clear();
  g.run(48);
  ASSERT_EQ(g.e.exportStart(u8(dir() / "fade.wav"), 2, 2, 1, 1, false), 0);
  const auto t0 = std::chrono::steady_clock::now();
  while (g.l.back() != 0.f && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(20)) g.run(48);  // the device goes on
  EXPECT_EQ(g.l.back(), 0.f);
  EXPECT_LT(g.step(), 0.5f / kFade * 1.5f);
  EXPECT_EQ(waitExport(g.e), ExportJob::kDone);
}

TEST(FilePreview, ARequestWaitingForAWorkerIsDroppedByAnExport) {
  Rig g;
  const int ch = g.e.addChannel(sineWav("hit3.wav", 440, 0.2));
  ASSERT_EQ(g.e.setStep(ch, 0, true), 0);
  const std::string s = dcWav("wait.wav", 0.5f, 0.5f, 5);
  musian::FilePreview::setDecodeDelayForTest(1500);  // every worker busy past the export
  for (int i = 0; i < 9; ++i) EXPECT_EQ(g.e.previewFile(s, 1.f), 0);
  EXPECT_EQ(g.e.previewFilePos(), 0.0);
  EXPECT_EQ(g.e.exportStart(u8(dir() / "wait_out.wav"), 2, 2, 1, 1, false), 0);
  EXPECT_EQ(waitExport(g.e), ExportJob::kDone);
  musian::FilePreview::setDecodeDelayForTest(0);
  g.clear();
  for (int i = 0; i < 300; ++i) {
    g.e.previewFilePos();
    g.run(kBlock);
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  EXPECT_EQ(g.peak(0, g.l.size()), 0.f);
  EXPECT_EQ(g.e.previewFilePos(), -1.0);
}

TEST(FilePreview, SlowDriveBuffersMoreAfterEachUnderrun) {
  Rig g;
  musian::FilePreview::setDecodeDelayForTest(60);  // decodes at 0.7x real time
  EXPECT_EQ(g.e.previewFile(dcWav("slow.wav", 0.5f, 0.5f, 30), 1.f), 0);
  const bool sounds = g.untilSound();
  g.clear();
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 1; i <= 500; ++i) {  // 5 s in real time
    g.run(kBlock);
    std::this_thread::sleep_until(t0 + std::chrono::milliseconds(10 * i));
  }
  musian::FilePreview::setDecodeDelayForTest(0);
  ASSERT_TRUE(sounds);
  int gaps = 0;
  for (size_t i = 1; i < g.l.size(); ++i) gaps += g.l[i] == 0.f && g.l[i - 1] != 0.f;
  EXPECT_GE(gaps, 1);
  EXPECT_LE(gaps, 6);
  EXPECT_LT(g.step(), 0.5f / kFade * 1.5f);
  EXPECT_GT(g.peak(0, g.l.size()), 0.4f);
}

namespace {
struct ManualDevice : musian::AudioDevice {
  explicit ManualDevice(std::function<void(float*, int)>* out) : cb(out) {}
  bool open(int, std::function<void(float*, int)> f) override {
    *cb = std::move(f);
    return true;
  }
  void close() override { *cb = nullptr; }
  int bufferFrames() const override { return kBlock; }
  std::function<void(float*, int)>* cb;
};
}  // namespace

TEST(FilePreview, StoppedWhileTheDeviceIsOffStaysSilent) {
  std::function<void(float*, int)> cb;
  Engine e(kRate, [&] { return std::make_unique<ManualDevice>(&cb); });
  ASSERT_EQ(e.startDevice(), 0);
  ASSERT_EQ(e.previewFile(dcWav("off.wav", 0.5f, 0.5f, 5), 1.f), 0);
  std::vector<float> o(kBlock * 2);
  const auto t0 = std::chrono::steady_clock::now();
  while (o[0] == 0.f && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(10)) {
    cb(o.data(), kBlock);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  ASSERT_NE(o[0], 0.f);
  e.stopDevice();
  e.previewFileStop();
  ASSERT_EQ(e.startDevice(), 0);
  cb(o.data(), kBlock);
  for (float v : o) ASSERT_EQ(v, 0.f);
  e.stopDevice();
}

TEST(FilePreview, DestroyWhileLoadingAndWhilePlaying) {
  const std::string s = sineWav("destroy.wav", 440, 20, 44100);
  for (int i = 0; i < 20; ++i) {
    Engine e(kRate, nullptr);
    ASSERT_EQ(e.previewFile(s, 1.f), 0);
    if (i % 2) std::this_thread::sleep_for(std::chrono::milliseconds(i));
    std::vector<float> o(960);
    if (i % 3) e.renderOffline(o.data(), 480);
  }
}

TEST(FilePreview, CApi) {
  MusianEngine* e = musian_create(kRate);
  const std::string s = dcWav("c.wav", 0.5f, 0.5f, 0.2);
  EXPECT_EQ(musian_preview_file(nullptr, s.c_str(), 1.f), -1);
  EXPECT_EQ(musian_preview_file(e, nullptr, 1.f), -1);
  EXPECT_EQ(musian_preview_file(e, s.c_str(), NAN), -1);
  EXPECT_EQ(musian_preview_file(e, s.c_str(), 1.f), 0);
  EXPECT_GE(musian_preview_file_pos(e), 0.0);
  EXPECT_EQ(musian_preview_file_gain(e, 0.5f), 0);
  EXPECT_EQ(musian_preview_file_stop(e), 0);
  EXPECT_EQ(musian_preview_file_pos(e), -1.0);
  musian_destroy(e);
}

TEST(FileOverview, KeepsABinReadInPart) {
  // A FLAC of 10 s by its header with a single block of 4096 frames.
  std::vector<uint8_t> f = {'f', 'L', 'a', 'C', 0x80, 0, 0, 34, 0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0};
  const uint64_t packed = (uint64_t{44100} << 44) | (uint64_t{1} << 41) | (uint64_t{15} << 36) | uint64_t{441000};
  for (int i = 7; i >= 0; --i) f.push_back(static_cast<uint8_t>(packed >> (8 * i)));
  f.insert(f.end(), 16, 0);
  // Constant subframes: 0.25 and 0.5.
  std::vector<uint8_t> fr = {0xFF, 0xF8, 0xC0, 0x18, 0, 0, 0, 0x20, 0, 0, 0x40, 0, 0, 0};
  const auto crc = [](const uint8_t* d, size_t n, int bits, unsigned poly) {
    unsigned c = 0;
    for (size_t i = 0; i < n; ++i) {
      c ^= static_cast<unsigned>(d[i]) << (bits - 8);
      for (int k = 0; k < 8; ++k) c = (c >> (bits - 1)) & 1 ? (c << 1) ^ poly : c << 1;
      c &= (1u << bits) - 1;
    }
    return c;
  };
  fr[5] = static_cast<uint8_t>(crc(fr.data(), 5, 8, 0x07));
  const unsigned c = crc(fr.data(), 12, 16, 0x8005);
  fr[12] = static_cast<uint8_t>(c >> 8);
  fr[13] = static_cast<uint8_t>(c);
  f.insert(f.end(), fr.begin(), fr.end());
  float pk[8] = {};
  ASSERT_EQ(musian_file_overview(rawFile("part.flac", f.data(), f.size()).c_str(), pk, 4, nullptr, nullptr, nullptr,
                                 nullptr), 4);
  EXPECT_NEAR(pk[1], 0.5f, 1e-3f);
  EXPECT_EQ(pk[3], 0.f);
}

TEST(FileOverview, PeaksRateChannelsAndLength) {
  const std::string s = wav(dir() / "ov.wav", 44100, 44100, [](int64_t i) { return i < 22050 ? 0.5f : -0.25f; },
                            [](int64_t) { return 0.f; });
  float pk[8] = {};
  int rate = 0, ch = 0;
  int64_t frames = 0;
  ASSERT_EQ(musian_file_overview(s.c_str(), pk, 4, &rate, &ch, &frames, nullptr), 4);
  EXPECT_EQ(rate, 44100);
  EXPECT_EQ(ch, 2);
  EXPECT_EQ(frames, 44100);
  EXPECT_FLOAT_EQ(pk[1], 0.5f);   // max of both channels
  EXPECT_FLOAT_EQ(pk[0], 0.f);    // min
  EXPECT_FLOAT_EQ(pk[6], -0.25f);
  EXPECT_FLOAT_EQ(pk[7], 0.f);
  const std::string m = rawFile("ov.mp3", kTinyMp3, sizeof(kTinyMp3));
  ASSERT_EQ(musian_file_overview(m.c_str(), pk, 4, &rate, &ch, &frames, nullptr), 4);
  EXPECT_EQ(ch, 1);
  EXPECT_NEAR(static_cast<double>(frames), 0.4 * 44100, 3000);
  EXPECT_GT(pk[3], 0.3f);
  EXPECT_EQ(musian_file_overview("nope.wav", pk, 4, nullptr, nullptr, nullptr, nullptr), -2);
  EXPECT_EQ(musian_file_overview(s.c_str(), pk, 0, nullptr, nullptr, nullptr, nullptr), -1);
  const int32_t cancel = 1;
  EXPECT_EQ(musian_file_overview(s.c_str(), pk, 4, nullptr, nullptr, nullptr, &cancel), -5);
}
