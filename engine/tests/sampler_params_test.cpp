#include <gtest/gtest.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <functional>
#include <random>
#include <string>
#include <thread>
#include <chrono>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

struct N {
  int32_t start, len;
  uint8_t pitch;
  float vel;
};

class SamplerParams : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_sparams_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
            std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
    ASSERT_EQ(musian_set_bpm(eng_, 120.0), 0);
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  int channel(int64_t frames, const std::function<float(int64_t)>& f, const std::string& name) {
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
    const int ch = musian_add_channel(eng_, path.c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  // Ramp 0..1 over `frames`: the output value tells the read position.
  int ramp(int64_t frames, const std::string& name = "ramp.wav") {
    return channel(frames, [frames](int64_t i) { return static_cast<float>(i) / static_cast<float>(frames); }, name);
  }
  int dc(int64_t frames = kRate, float v = 0.5f, const std::string& name = "dc.wav") {
    return channel(frames, [v](int64_t) { return v; }, name);
  }
  int setNotes(int ch, const std::vector<N>& ns) {
    std::vector<int32_t> s, l;
    std::vector<uint8_t> p, m;
    std::vector<float> v;
    for (const N& n : ns) {
      s.push_back(n.start);
      l.push_back(n.len);
      p.push_back(n.pitch);
      v.push_back(n.vel);
      m.push_back(0);
    }
    return musian_set_channel_notes(eng_, ch, s.data(), l.data(), p.data(), v.data(), m.data(),
                                    static_cast<int>(ns.size()));
  }
  std::vector<float> render(int64_t frames, int block = 509) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    for (int64_t f = 0; f < frames; f += block) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - f));
      musian_render_offline(eng_, out.data() + f * 2, n);
    }
    return out;
  }
  static uint64_t hash(const std::vector<float>& v) {
    uint64_t h = 1469598103934665603ull;
    for (float x : v) {
      uint32_t b;
      std::memcpy(&b, &x, 4);
      h = (h ^ b) * 1099511628211ull;
    }
    return h;
  }
  // Fixture project: sine + dc channels, steps, pitched/velocity notes, pan.
  uint64_t fixtureHash(const std::function<void(int, int)>& pre = {}) {
    const int a = channel(30000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 330.0 * i / kRate)); },
                          "sine.wav");
    const int b = dc(9000, 0.3f, "dcfix.wav");
    EXPECT_EQ(setNotes(a, {{0, 30, 72, 1.f}, {24, 50, 79, 0.6f}, {96, 24, 60, 0.9f}, {150, 100, 84, 0.5f}}), 0);
    for (int s : {0, 3, 4, 8, 11, 15}) EXPECT_EQ(musian_set_step(eng_, b, s, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, b, -0.4f), 0);
    if (pre) pre(a, b);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }

  int set(int ch, int param, float v) { return musian_channel_sampler_param(eng_, ch, param, v); }
  float get(int ch, int param) { return musian_channel_sampler_get(eng_, ch, param); }
  // Mean slope over [f, f + n) of the left channel.
  static double slope(const std::vector<float>& out, int64_t f, int n = 100) {
    return (static_cast<double>(out[(f + n) * 2]) - static_cast<double>(out[f * 2])) / n;
  }
  static int64_t lastNonZero(const std::vector<float>& out) {
    for (int64_t f = static_cast<int64_t>(out.size() / 2) - 1; f >= 0; --f)
      if (out[f * 2] != 0.f) return f;
    return -1;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

// Golden value captured from the engine before sampler params existed.
TEST_F(SamplerParams, DefaultsRenderBitIdentical) {
  const uint64_t h = fixtureHash();

  EXPECT_EQ(h, 0xab17ce02cd4e9790ull);
}

enum P {
  kStart = 0, kLoopOn, kLoopStart, kLoopEnd, kPingPong, kDeclick, kReverse, kRoot, kFine, kPitch,
  kMaxVoices, kMono, kPorta, kSlide, kCutGroup, kCutBy
};
constexpr float kVol = 0.78f;  // default channel volume (centre pan: gain = volume)

TEST_F(SamplerParams, ExplicitDefaultsRenderBitIdentical) {
  const uint64_t h = fixtureHash([this](int a, int b) {
    for (int ch : {a, b}) {
      const float defs[16] = {0, 0, 0, 1, 0, 1, 0, 72, 0, 0, 0, 0, 0, 0, 0, 0};
      for (int p = 0; p < 16; ++p) ASSERT_EQ(set(ch, p, defs[p]), 0) << p;
    }
  });
  EXPECT_EQ(h, 0xab17ce02cd4e9790ull);
}

TEST_F(SamplerParams, ApiValidationAndDefaults) {
  const int ch = dc(1000);
  const float defs[16] = {0, 0, 0, 1, 0, 1, 0, 72, 0, 0, 0, 0, 0, 0, 0, 0};
  for (int p = 0; p < 16; ++p) EXPECT_EQ(get(ch, p), defs[p]) << p;
  EXPECT_EQ(set(999, kStart, 0.f), -1);
  EXPECT_EQ(set(ch, 16, 0.f), -2);
  EXPECT_EQ(set(ch, -1, 0.f), -2);
  EXPECT_TRUE(std::isnan(get(999, kStart)));
  EXPECT_TRUE(std::isnan(get(ch, 16)));
  const float bad[][2] = {{kStart, 1.5f}, {kStart, -0.1f}, {kLoopOn, 0.5f}, {kLoopOn, 2.f}, {kLoopStart, 1.1f},
                          {kLoopEnd, -1.f}, {kDeclick, 6.f}, {kDeclick, 1.5f}, {kRoot, 128.f}, {kFine, 101.f},
                          {kFine, -101.f}, {kPitch, 201.f}, {kMaxVoices, 33.f}, {kSlide, 2001.f},
                          {kCutGroup, 33.f}, {kCutBy, -1.f}, {kMono, NAN}, {kPitch, INFINITY}};
  for (const auto& b : bad) EXPECT_EQ(set(ch, static_cast<int>(b[0]), b[1]), -3) << b[0] << " " << b[1];
  const float good[][2] = {{kStart, 0.5f}, {kLoopOn, 1.f}, {kLoopStart, 0.2f}, {kLoopEnd, 0.8f}, {kPingPong, 1.f},
                           {kDeclick, 5.f}, {kReverse, 1.f}, {kRoot, 60.f}, {kFine, -100.f}, {kPitch, 200.f},
                           {kMaxVoices, 32.f}, {kMono, 1.f}, {kPorta, 1.f}, {kSlide, 2000.f}, {kCutGroup, 32.f},
                           {kCutBy, 3.f}};
  for (const auto& g : good) {
    EXPECT_EQ(set(ch, static_cast<int>(g[0]), g[1]), 0) << g[0];
    EXPECT_EQ(get(ch, static_cast<int>(g[0])), g[1]) << g[0];
  }
}

TEST_F(SamplerParams, StartOffsetHalfStartsMidFile) {
  const int ch = ramp(48000);
  ASSERT_EQ(set(ch, kStart, 0.5f), 0);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);
  const auto out = render(30000);
  EXPECT_NEAR(out[0], kVol * 0.5f, 1e-4);
  EXPECT_NEAR(static_cast<double>(lastNonZero(out)), 23999.0, 2.0);
}

TEST_F(SamplerParams, RootFinePitchRatesExact) {
  const double unit = kVol / 48000.0;  // ramp slope at rate 1
  const int ch = ramp(48000);
  ASSERT_EQ(set(ch, kRoot, 60.f), 0);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  auto out = render(4000);
  EXPECT_NEAR(slope(out, 1000) / unit, 2.0, 1e-3);
  render(48000);  // let it end
  ASSERT_EQ(set(ch, kRoot, 72.f), 0);
  ASSERT_EQ(set(ch, kFine, 50.f), 0);
  ASSERT_EQ(set(ch, kPitch, 100.f), 0);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  out = render(4000);
  EXPECT_NEAR(slope(out, 1000) / unit, std::exp2(150.0 / 1200.0), 1e-3);
  render(48000);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);  // steps play C5 against the root too
  out = render(4000);
  EXPECT_NEAR(slope(out, 1000) / unit, std::exp2(150.0 / 1200.0), 1e-3);
}

TEST_F(SamplerParams, ReversePlaysBackwards) {
  const int ch = ramp(48000);
  ASSERT_EQ(set(ch, kReverse, 1.f), 0);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);
  const auto out = render(50000);
  EXPECT_NEAR(out[0], kVol * 47999.f / 48000.f, 1e-4);
  EXPECT_NEAR(slope(out, 1000) / (kVol / 48000.0), -1.0, 1e-3);
  EXPECT_NEAR(static_cast<double>(lastNonZero(out)), 47999.0, 2.0);
}

TEST_F(SamplerParams, LoopHoldsWhileNoteHeldWithCrossfade) {
  const int ch = ramp(4800);
  ASSERT_EQ(set(ch, kLoopOn, 1.f), 0);
  ASSERT_EQ(set(ch, kLoopStart, 0.25f), 0);
  ASSERT_EQ(set(ch, kLoopEnd, 0.75f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}}), 0);  // 24000 frames held
  musian_play(eng_);
  const auto out = render(26000);
  float maxStep = 0.f, lo = 1.f, hi = 0.f;
  for (int f = 4000; f < 23900; ++f) {
    maxStep = std::max(maxStep, std::fabs(out[f * 2] - out[(f - 1) * 2]));
    lo = std::min(lo, out[f * 2]);
    hi = std::max(hi, out[f * 2]);
  }
  EXPECT_LT(maxStep, kVol * 0.5f / 64.f + 1e-3f);  // the 0.75 -> 0.25 jump is crossfaded
  EXPECT_GT(lo, kVol * 0.2f);
  EXPECT_LT(hi, kVol * 0.76f);
  for (int f = 24000 + 490; f < 26000; ++f) ASSERT_EQ(out[f * 2], 0.f) << f;
}

TEST_F(SamplerParams, LoopStopsAfterNoteOff) {
  const int ch = ramp(4800);
  ASSERT_EQ(set(ch, kLoopOn, 1.f), 0);
  ASSERT_EQ(set(ch, kDeclick, 0.f), 0);  // no release: plays on to the end
  ASSERT_EQ(setNotes(ch, {{0, 2, 72, 1.f}}), 0);  // 500 frames
  musian_play(eng_);
  const auto out = render(12000);
  EXPECT_NEAR(static_cast<double>(lastNonZero(out)), 499.0, 1.0);
}

TEST_F(SamplerParams, PingPongTurnsAtLoopEnd) {
  const int ch = ramp(4800);
  ASSERT_EQ(set(ch, kLoopOn, 1.f), 0);
  ASSERT_EQ(set(ch, kPingPong, 1.f), 0);
  ASSERT_EQ(set(ch, kLoopStart, 0.25f), 0);
  ASSERT_EQ(set(ch, kLoopEnd, 0.75f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}}), 0);
  musian_play(eng_);
  const auto out = render(24000);
  const double unit = kVol / 4800.0;
  EXPECT_NEAR(slope(out, 3700, 50) / unit, -1.0, 1e-2);  // turned at 3600, going down
  EXPECT_NEAR(slope(out, 6100, 50) / unit, 1.0, 1e-2);   // turned at 6000 (= 0.25), going up
  float hi = 0.f, lo = 1.f;
  for (int f = 2000; f < 23000; ++f) {
    hi = std::max(hi, out[f * 2]);
    lo = std::min(lo, out[f * 2]);
  }
  EXPECT_LT(hi, kVol * 0.7505f);
  EXPECT_GT(lo, kVol * 0.2495f);
}

TEST_F(SamplerParams, LoopReversePingPongEdgesStaySafe) {
  int idx = 0;
  for (int64_t frames : {1, 5, 100, 130, 4800})
    for (float ls : {0.f, 0.5f, 1.f})
      for (float le : {0.f, 0.5f, 1.f})
        for (int flags = 0; flags < 4; ++flags) {
          const int ch = ramp(frames, "r" + std::to_string(idx++) + ".wav");
          ASSERT_EQ(set(ch, kLoopOn, 1.f), 0);
          ASSERT_EQ(set(ch, kLoopStart, ls), 0);
          ASSERT_EQ(set(ch, kLoopEnd, le), 0);
          ASSERT_EQ(set(ch, kReverse, (flags & 1) ? 1.f : 0.f), 0);
          ASSERT_EQ(set(ch, kPingPong, (flags & 2) ? 1.f : 0.f), 0);
          ASSERT_EQ(set(ch, kStart, ls), 0);
          ASSERT_EQ(set(ch, kRoot, 0.f), 0);  // pitch 127 plays ~1500x fast
          ASSERT_EQ(setNotes(ch, {{0, 12, 127, 1.f}, {0, 12, 72, 1.f}, {0, 12, 0, 1.f}}), 0);
          musian_stop(eng_);
          musian_play(eng_);
          for (float s : render(3000, 256)) ASSERT_TRUE(std::isfinite(s) && std::fabs(s) <= 3.f);
          ASSERT_EQ(musian_remove_channel(eng_, ch), 0);
          render(1000);
        }
}

TEST_F(SamplerParams, DeclickRampLengths) {
  // Mode -> (in, out) ramp frames at 48 kHz.
  const int expect[6][2] = {{0, 0}, {0, 480}, {0, 480}, {960, 960}, {4800, 4800}, {9600, 9600}};
  for (int mode = 0; mode < 6; ++mode) {
    MusianEngine* e = eng_;
    const int ch = dc(48000, 0.5f, "d" + std::to_string(mode) + ".wav");
    ASSERT_EQ(set(ch, kDeclick, static_cast<float>(mode)), 0);
    ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}}), 0);  // note-off at 24000
    musian_stop(e);
    musian_play(e);
    const auto out = render(36000);
    const float full = kVol * 0.5f;
    int in = 0;
    while (in < 20000 && out[in * 2] < full * (1.f - 1e-6f)) ++in;
    int64_t last = 23999;
    for (int64_t f = 24000; f < 36000; ++f)
      if (out[f * 2] != 0.f) last = f;
    EXPECT_EQ(in, expect[mode][0]) << mode;
    EXPECT_NEAR(static_cast<double>(last - 23999), expect[mode][1], 2.0) << mode;
    ASSERT_EQ(musian_remove_channel(e, ch), 0);
    render(20000);
  }
  // Transient declicks the attack only when starting inside the sample.
  const int ch = dc(48000, 0.5f, "dt.wav");
  ASSERT_EQ(set(ch, kDeclick, 2.f), 0);
  ASSERT_EQ(set(ch, kStart, 0.1f), 0);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);
  const auto out = render(2000);
  int in = 0;
  while (in < 2000 && out[in * 2] < kVol * 0.5f * (1.f - 1e-6f)) ++in;
  EXPECT_EQ(in, 480);
}

// a is cut by group 1; b (cut group 1) starts 250 frames later, same block.
TEST_F(SamplerParams, CutGroupSampleAccurateWithinBlock) {
  for (int order = 0; order < 2; ++order) {
    const std::string sfx = std::to_string(order);
    int a, b;
    if (order == 0) {
      a = dc(48000, 0.5f, "a" + sfx + ".wav");
      b = dc(48000, 0.25f, "b" + sfx + ".wav");
    } else {  // b's triggers come first in channel order
      b = dc(48000, 0.25f, "b" + sfx + ".wav");
      a = dc(48000, 0.5f, "a" + sfx + ".wav");
    }
    ASSERT_EQ(set(a, kCutBy, 1.f), 0);
    ASSERT_EQ(set(b, kCutGroup, 1.f), 0);
    ASSERT_EQ(setNotes(a, {{0, 96, 72, 1.f}}), 0);
    ASSERT_EQ(setNotes(b, {{1, 96, 72, 1.f}}), 0);  // tick 1 = 250 frames
    musian_stop(eng_);
    musian_play(eng_);
    const auto out = render(4000, 1024);
    EXPECT_FLOAT_EQ(out[249 * 2], kVol * 0.5f) << order;
    EXPECT_NEAR(out[250 * 2], kVol * (0.25f + 0.5f * 480.f / 481.f), 1e-5) << order;
    for (int f = 250 + 481; f < 4000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.25f) << order << " " << f;
    ASSERT_EQ(musian_remove_channel(eng_, a), 0);
    ASSERT_EQ(musian_remove_channel(eng_, b), 0);
    render(2000);
  }
}

TEST_F(SamplerParams, CutItself) {
  const int ch = dc(48000, 0.5f);
  ASSERT_EQ(set(ch, kCutGroup, 2.f), 0);
  ASSERT_EQ(set(ch, kCutBy, 2.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {10, 96, 72, 1.f}}), 0);  // second at 2500
  musian_play(eng_);
  const auto out = render(6000);
  EXPECT_FLOAT_EQ(out[2499 * 2], kVol * 0.5f);
  EXPECT_GT(out[2500 * 2], kVol * 0.99f);  // old one fading, new one on: no gap
  for (int f = 2500 + 481; f < 6000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.5f) << f;
}

TEST_F(SamplerParams, MaxVoicesStealsOldestWithRelease) {
  const int ch = dc(48000, 0.25f);
  ASSERT_EQ(set(ch, kMaxVoices, 1.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {10, 96, 72, 1.f}}), 0);
  musian_play(eng_);
  auto out = render(6000);
  EXPECT_FLOAT_EQ(out[2499 * 2], kVol * 0.25f);
  EXPECT_NEAR(out[2500 * 2], kVol * 0.25f * (1.f + 480.f / 481.f), 1e-5);  // fades, no click
  for (int f = 2500 + 481; f < 6000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.25f) << f;
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(set(ch, kMaxVoices, 2.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {4, 96, 72, 1.f}, {10, 96, 72, 1.f}}), 0);
  musian_play(eng_);
  out = render(6000);
  for (int f = 2500 + 481; f < 6000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.5f) << f;
}

TEST_F(SamplerParams, MonoPortaGlidesOverSlideTime) {
  const int ch = ramp(96000);
  ASSERT_EQ(set(ch, kMono, 1.f), 0);
  ASSERT_EQ(set(ch, kPorta, 1.f), 0);
  ASSERT_EQ(set(ch, kSlide, 100.f), 0);  // 4800 frames
  ASSERT_EQ(setNotes(ch, {{0, 24, 72, 1.f}, {24, 96, 84, 1.f}}), 0);  // octave up at 6000
  musian_play(eng_);
  const auto out = render(20000);
  const double unit = kVol / 96000.0;
  EXPECT_NEAR(slope(out, 6000 + 2400 - 5, 10) / unit, std::sqrt(2.0), 0.01);  // halfway (log)
  EXPECT_NEAR(slope(out, 6000 + 4800 + 100) / unit, 2.0, 1e-3);
  // Without porta the new note jumps at once.
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(set(ch, kPorta, 0.f), 0);
  musian_play(eng_);
  const auto out2 = render(20000);
  EXPECT_NEAR(slope(out2, 6000 + 600) / unit, 2.0, 1e-3);
}

TEST_F(SamplerParams, StretchAndPitchCombine) {
  const int ch = dc(48000, 0.5f);
  const int64_t gen = musian_stretch_generation(eng_);
  ASSERT_EQ(musian_set_original_bpm(eng_, ch, 1, 60.0), 0);  // 120 BPM project: half as long
  for (int i = 0; i < 500 && musian_stretch_generation(eng_) == gen; ++i)
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  ASSERT_NE(musian_stretch_generation(eng_), gen);
  render(16);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);
  const int64_t len0 = lastNonZero(render(60000)) + 1;
  ASSERT_EQ(set(ch, kPitch, 200.f), 0);
  ASSERT_EQ(musian_preview_channel(eng_, ch), 0);
  const int64_t len1 = lastNonZero(render(60000)) + 1;
  EXPECT_NEAR(static_cast<double>(len0), 24000.0, 600.0);
  EXPECT_NEAR(static_cast<double>(len1), static_cast<double>(len0) / std::exp2(2.0 / 12.0), 2.0);
}

TEST_F(SamplerParams, PitchAutomationDrivesPitchCents) {
  const int ch = ramp(96000);
  ASSERT_EQ(set(ch, kPitch, 50.f), 0);
  const int tr = musian_add_track(eng_);
  ASSERT_GT(tr, 0);
  const int id = musian_automation_create(eng_, 2, ch, 0, 0);
  ASSERT_GT(id, 0);
  const float t[1] = {0}, v[1] = {0.75f};  // +100 cents
  ASSERT_EQ(musian_automation_set_points(eng_, id, t, v, nullptr, nullptr, 1), 0);
  ASSERT_GT(musian_add_automation_clip(eng_, tr, id, 0, 96000, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  render(512);
  EXPECT_FLOAT_EQ(get(ch, kPitch), 100.f);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(4000);
  EXPECT_NEAR(slope(out, 1000) / (kVol / 96000.0), std::exp2(100.0 / 1200.0), 1e-3);
  ASSERT_EQ(musian_automation_delete(eng_, id), 0);
  EXPECT_FLOAT_EQ(get(ch, kPitch), 50.f);
}

TEST_F(SamplerParams, MonoAndMaxVoicesHoldForSameFrameChords) {
  const int ch = dc(48000, 0.25f);
  ASSERT_EQ(set(ch, kMono, 1.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {0, 96, 72, 1.f}, {0, 96, 72, 1.f}}), 0);
  musian_play(eng_);
  auto out = render(3000);
  for (int f = 0; f < 3000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.25f) << f;  // one voice, no blip
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(set(ch, kMono, 0.f), 0);
  ASSERT_EQ(set(ch, kMaxVoices, 2.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {0, 96, 72, 1.f}, {0, 96, 72, 1.f}, {0, 96, 72, 1.f}}), 0);
  musian_play(eng_);
  out = render(3000);
  for (int f = 0; f < 3000; ++f) ASSERT_FLOAT_EQ(out[f * 2], kVol * 0.5f) << f;
}
