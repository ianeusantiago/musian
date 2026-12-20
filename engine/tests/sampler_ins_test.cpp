// Plan 17: sampler INS tab (envelopes, LFOs, channel filter).
#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <functional>
#include <random>
#include <string>
#include <vector>

#include "dr_wav.h"
#include "musian/musian_engine.h"

namespace fs = std::filesystem;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;
constexpr float kVol = 0.78f;

enum Target { kTPan = 0, kTVol, kTModX, kTModY, kTPitch, kTFilter };
enum EnvP { kOn = 0, kDelay, kAttack, kHold, kDecay, kSustain, kRelease, kTA, kTD, kTR, kAmt, kEnvTempo };
enum LfoP { kLAmt = 20, kLSpeed, kLDelay, kLAttack, kLShape, kLTempo, kLGlobal };

// Normalised knob values (same curves as the Musian Synth).
float longT(double sec) { return static_cast<float>(std::cbrt(sec / 10.0)); }   // attack/decay/release
float shortT(double sec) { return static_cast<float>(std::cbrt(sec / 2.0)); }   // delay/hold, LFO delay/attack
float lfoFree(double hz) { return static_cast<float>(std::log(hz / 0.05) / std::log(400.0)); }

struct N {
  int32_t start, len;
  uint8_t pitch;
  float vel;
};

class SamplerIns : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_sins_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
            std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = open();
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  static MusianEngine* open() {
    MusianEngine* e = musian_create(kRate);
    EXPECT_NE(e, nullptr);
    EXPECT_EQ(musian_set_bpm(e, 120.0), 0);
    return e;
  }
  std::string wav(int64_t frames, const std::function<float(int64_t)>& f, const std::string& name) {
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i) data[i * 2] = data[i * 2 + 1] = f(i);
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = kRate;
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / name).string();
    drwav w;
    EXPECT_TRUE(drwav_init_file_write(&w, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&w, static_cast<drwav_uint64>(frames), data.data());
    drwav_uninit(&w);
    return path;
  }
  int channel(int64_t frames, const std::function<float(int64_t)>& f, const std::string& name) {
    const int ch = musian_add_channel(eng_, wav(frames, f, name).c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  int dc(int64_t frames = kRate, float v = 0.5f, const std::string& name = "dc.wav") {
    return channel(frames, [v](int64_t) { return v; }, name);
  }
  int ramp(int64_t frames, const std::string& name = "ramp.wav") {
    return channel(frames, [frames](int64_t i) { return static_cast<float>(i) / static_cast<float>(frames); }, name);
  }
  int sine(double hz, int64_t frames, const std::string& name) {
    return channel(frames, [hz](int64_t i) { return 0.5f * static_cast<float>(std::sin(2 * kPi * hz * i / kRate)); },
                   name);
  }
  int noise(int64_t frames, const std::string& name = "noise.wav") {
    std::mt19937 rng(7);
    std::uniform_real_distribution<float> d(-0.5f, 0.5f);
    std::vector<float> v(static_cast<size_t>(frames));
    for (float& x : v) x = d(rng);
    return channel(frames, [&v](int64_t i) { return v[static_cast<size_t>(i)]; }, name);
  }
  static int setNotes(MusianEngine* e, int ch, const std::vector<N>& ns) {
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
    return musian_set_channel_notes(e, ch, s.data(), l.data(), p.data(), v.data(), m.data(),
                                    static_cast<int>(ns.size()));
  }
  int setNotes(int ch, const std::vector<N>& ns) { return setNotes(eng_, ch, ns); }
  static std::vector<float> render(MusianEngine* e, int64_t frames, int block = 509) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    for (int64_t f = 0; f < frames; f += block) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - f));
      musian_render_offline(e, out.data() + f * 2, n);
    }
    return out;
  }
  std::vector<float> render(int64_t frames, int block = 509) { return render(eng_, frames, block); }
  static uint64_t hash(const std::vector<float>& v) {
    uint64_t h = 1469598103934665603ull;
    for (float x : v) {
      uint32_t b;
      std::memcpy(&b, &x, 4);
      h = (h ^ b) * 1099511628211ull;
    }
    return h;
  }
  // Same fixture as sampler_params_test (golden from before sampler params).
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
  int ins(int ch, int t, int p, float v) { return musian_channel_ins_param(eng_, ch, t, p, v); }
  float insGet(int ch, int t, int p) { return musian_channel_ins_get(eng_, ch, t, p); }
  void volEnv(int ch, double del, double att, double hold, double dec, float sus, double rel) {
    ASSERT_EQ(ins(ch, kTVol, kOn, 1), 0);
    ASSERT_EQ(ins(ch, kTVol, kDelay, shortT(del)), 0);
    ASSERT_EQ(ins(ch, kTVol, kAttack, longT(att)), 0);
    ASSERT_EQ(ins(ch, kTVol, kHold, shortT(hold)), 0);
    ASSERT_EQ(ins(ch, kTVol, kDecay, longT(dec)), 0);
    ASSERT_EQ(ins(ch, kTVol, kSustain, sus), 0);
    ASSERT_EQ(ins(ch, kTVol, kRelease, longT(rel)), 0);
  }
  static double rms(const std::vector<float>& out, int64_t from, int64_t to, int side = 0) {
    double s = 0;
    for (int64_t f = from; f < to; ++f) s += static_cast<double>(out[f * 2 + side]) * out[f * 2 + side];
    return std::sqrt(s / static_cast<double>(to - from));
  }
  static double hfEnergy(const std::vector<float>& out, int64_t from, int64_t to) {
    double s = 0;
    for (int64_t f = from + 1; f < to; ++f) {
      const double d = static_cast<double>(out[f * 2]) - out[(f - 1) * 2];
      s += d * d;
    }
    return s;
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

TEST_F(SamplerIns, DefaultsRenderBitIdentical) { EXPECT_EQ(fixtureHash(), 0xab17ce02cd4e9790ull); }

TEST_F(SamplerIns, ExplicitDefaultsAndEnvOffKeepOldOutput) {
  const uint64_t h = fixtureHash([this](int a, int b) {
    for (int ch : {a, b}) {
      for (int t = kTVol; t <= kTPitch; ++t) {  // every envelope shaped but off
        ASSERT_EQ(ins(ch, t, kOn, 0), 0);
        ASSERT_EQ(ins(ch, t, kAttack, 0.3f), 0);
        ASSERT_EQ(ins(ch, t, kDecay, 0.2f), 0);
        ASSERT_EQ(ins(ch, t, kSustain, 0.1f), 0);
        ASSERT_EQ(ins(ch, t, kAmt, -0.7f), 0);
        ASSERT_EQ(ins(ch, t, kTA, 0.5f), 0);
      }
      for (int t = kTPan; t <= kTPitch; ++t) {  // LFOs shaped, amount 0
        ASSERT_EQ(ins(ch, t, kLAmt, 0), 0);
        ASSERT_EQ(ins(ch, t, kLSpeed, 0.9f), 0);
        ASSERT_EQ(ins(ch, t, kLShape, 2), 0);
        ASSERT_EQ(ins(ch, t, kLGlobal, 1), 0);
      }
      ASSERT_EQ(ins(ch, kTFilter, 0, 1.f), 0);
      ASSERT_EQ(ins(ch, kTFilter, 1, 0.f), 0);
      ASSERT_EQ(ins(ch, kTFilter, 2, 0), 0);
    }
  });
  EXPECT_EQ(h, 0xab17ce02cd4e9790ull);
}

TEST_F(SamplerIns, ApiValidationAndDefaults) {
  const int ch = dc();
  EXPECT_EQ(ins(999, kTVol, kOn, 1), -1);
  EXPECT_EQ(ins(ch, 6, 0, 0), -2);
  EXPECT_EQ(ins(ch, -1, 20, 0), -2);
  for (int p = 0; p <= 11; ++p) EXPECT_EQ(ins(ch, kTPan, p, 0), -2) << p;  // pan has no envelope
  EXPECT_EQ(ins(ch, kTVol, 12, 0), -2);
  EXPECT_EQ(ins(ch, kTVol, 19, 0), -2);
  EXPECT_EQ(ins(ch, kTVol, 27, 0), -2);
  EXPECT_EQ(ins(ch, kTFilter, 3, 0), -2);
  EXPECT_EQ(ins(ch, kTFilter, 20, 0), -2);
  EXPECT_EQ(ins(ch, kTVol, kOn, 0.5f), -3);
  EXPECT_EQ(ins(ch, kTVol, kSustain, 1.5f), -3);
  EXPECT_EQ(ins(ch, kTVol, kAttack, -0.1f), -3);
  EXPECT_EQ(ins(ch, kTVol, kTA, 1.5f), -3);
  EXPECT_EQ(ins(ch, kTPitch, kAmt, -1.1f), -3);
  EXPECT_EQ(ins(ch, kTPan, kLAmt, 2.f), -3);
  EXPECT_EQ(ins(ch, kTPan, kLShape, 3), -3);
  EXPECT_EQ(ins(ch, kTPan, kLShape, 1.5f), -3);
  EXPECT_EQ(ins(ch, kTFilter, 2, 8), -3);
  EXPECT_EQ(ins(ch, kTFilter, 0, 1.01f), -3);
  EXPECT_EQ(ins(ch, kTVol, kSustain, std::nanf("")), -3);
  // Defaults.
  EXPECT_EQ(insGet(ch, kTVol, kOn), 0.f);
  EXPECT_EQ(insGet(ch, kTPan, kLAmt), 0.f);
  EXPECT_EQ(insGet(ch, kTFilter, 0), 1.f);
  EXPECT_EQ(insGet(ch, kTFilter, 1), 0.f);
  EXPECT_EQ(insGet(ch, kTFilter, 2), 0.f);
  EXPECT_TRUE(std::isnan(insGet(999, kTVol, kOn)));
  EXPECT_TRUE(std::isnan(insGet(ch, kTPan, kOn)));
  EXPECT_TRUE(std::isnan(insGet(ch, 7, 0)));
  // Round trip.
  EXPECT_EQ(ins(ch, kTModY, kTR, -0.25f), 0);
  EXPECT_EQ(insGet(ch, kTModY, kTR), -0.25f);
  EXPECT_EQ(ins(ch, kTPitch, kLShape, 2), 0);
  EXPECT_EQ(insGet(ch, kTPitch, kLShape), 2.f);
  EXPECT_EQ(ins(ch, kTFilter, 2, 7), 0);
  EXPECT_EQ(insGet(ch, kTFilter, 2), 7.f);
}

TEST_F(SamplerIns, VolumeEnvelopeStagesAndReleaseEndsVoice) {
  const int ch = dc(4 * kRate, 0.5f);
  volEnv(ch, 0.1, 0.1, 0.1, 0.1, 0.5f, 0.1);
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}}), 0);  // 1 beat = 24000 frames at 120 BPM
  musian_play(eng_);
  const auto out = render(40000);
  const double peak = kVol * 0.5;
  auto at = [&](int f) { return out[static_cast<size_t>(f) * 2] / peak; };
  EXPECT_NEAR(at(2400), 0.0, 1e-6);   // delay
  EXPECT_NEAR(at(4790), 0.0, 1e-2);
  EXPECT_NEAR(at(7200), 0.5, 1e-2);   // attack midpoint (linear)
  EXPECT_NEAR(at(12000), 1.0, 1e-3);  // hold
  EXPECT_NEAR(at(16800), 0.75, 1e-2); // decay midpoint
  EXPECT_NEAR(at(20000), 0.5, 1e-3);  // sustain
  EXPECT_NEAR(at(23900), 0.5, 1e-3);
  EXPECT_NEAR(at(26400), 0.25, 1e-2); // release midpoint
  EXPECT_LT(lastNonZero(out), 24000 + 4800 + 10);  // the voice ended with the release
  EXPECT_GT(lastNonZero(out), 24000 + 4700);
}

TEST_F(SamplerIns, TensionBendsMonotonically) {
  std::vector<double> mid;
  for (float t : {-0.8f, 0.f, 0.8f}) {
    MusianEngine* e = open();
    const int ch = musian_add_channel(e, wav(kRate, [](int64_t) { return 0.5f; }, "dct.wav").c_str());
    ASSERT_GT(ch, 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kOn, 1), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kAttack, longT(0.1)), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kTA, t), 0);
    ASSERT_EQ(musian_preview_note(e, ch, 72, 1.f), 0);
    const auto out = render(e, 6000);
    for (int f = 1; f < 4800; ++f) ASSERT_GE(out[f * 2], out[(f - 1) * 2]) << t << " " << f;
    mid.push_back(out[2400 * 2]);
    musian_destroy(e);
  }
  EXPECT_NEAR(mid[1], kVol * 0.25, 2e-3);
  EXPECT_NE(mid[0], mid[1]);
  EXPECT_NE(mid[2], mid[1]);
  EXPECT_TRUE((mid[0] < mid[1]) == (mid[1] < mid[2]));  // ordered by tension
}

TEST_F(SamplerIns, PitchEnvelopeAmountIsTwelveSemitonesAtSustain) {
  const int ch = ramp(96000);
  ASSERT_EQ(ins(ch, kTPitch, kOn, 1), 0);
  ASSERT_EQ(ins(ch, kTPitch, kAttack, 0), 0);
  ASSERT_EQ(ins(ch, kTPitch, kDecay, 0), 0);
  ASSERT_EQ(ins(ch, kTPitch, kSustain, 1), 0);
  const double unit = kVol / 96000.0;
  for (float amt : {1.f, -1.f, 0.5f}) {
    ASSERT_EQ(ins(ch, kTPitch, kAmt, amt), 0);
    ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
    const auto out = render(4000);
    const double s = (static_cast<double>(out[2100 * 2]) - out[2000 * 2]) / 100.0;
    EXPECT_NEAR(s / unit, std::exp2(amt), 1e-3) << amt;
    musian_stop(eng_);
    render(48000 * 2);  // let it end
  }
}

TEST_F(SamplerIns, ModXEnvelopeDrivesCutoff) {
  const int ch = noise(kRate);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const double open = hfEnergy(render(20000), 2000, 20000);
  render(40000);
  ASSERT_EQ(ins(ch, kTModX, kOn, 1), 0);
  ASSERT_EQ(ins(ch, kTModX, kAttack, 0), 0);
  ASSERT_EQ(ins(ch, kTModX, kDecay, longT(0.05)), 0);
  ASSERT_EQ(ins(ch, kTModX, kSustain, 1), 0);
  ASSERT_EQ(ins(ch, kTModX, kAmt, -0.6f), 0);  // cutoff 100 % -> 40 % (~315 Hz)
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const double closed = hfEnergy(render(20000), 4000, 20000);
  EXPECT_GT(open, 0.0);
  EXPECT_LT(closed, open * 0.05);
}

TEST_F(SamplerIns, LfoShapesSpeedAndInvert) {
  const int ch = dc(kRate, 0.5f);
  const double peak = kVol * 0.5;
  ASSERT_EQ(ins(ch, kTVol, kLSpeed, lfoFree(2.0)), 0);  // period 24000 frames
  struct Case {
    int shape;
    float amt;
    double at0, atQ, atH, at3Q;  // factor at phase 0, 1/4, 1/2, 3/4 (+ a tiny step)
  };
  const Case cases[] = {{0, 1.f, 0.5, 1.0, 0.5, 0.0},
                        {0, -1.f, 0.5, 0.0, 0.5, 1.0},
                        {1, 1.f, 0.0, 0.5, 1.0, 0.5},
                        {2, 1.f, 1.0, 1.0, 0.0, 0.0},
                        {0, 0.5f, 0.75, 1.0, 0.75, 0.5}};
  for (const Case& c : cases) {
    ASSERT_EQ(ins(ch, kTVol, kLShape, static_cast<float>(c.shape)), 0);
    ASSERT_EQ(ins(ch, kTVol, kLAmt, c.amt), 0);
    ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
    const auto out = render(24000);
    auto at = [&](int f) { return out[static_cast<size_t>(f) * 2] / peak; };
    EXPECT_NEAR(at(1), c.at0, 2e-3) << c.shape << c.amt;
    EXPECT_NEAR(at(6001), c.atQ, 2e-3) << c.shape << c.amt;
    EXPECT_NEAR(at(12001), c.atH, 2e-3) << c.shape << c.amt;
    EXPECT_NEAR(at(18001), c.at3Q, 2e-3) << c.shape << c.amt;
    render(48000);
  }
}

TEST_F(SamplerIns, LfoDelayAndAttackRampDepth) {
  const int ch = dc(kRate, 0.5f);
  const double peak = kVol * 0.5;
  ASSERT_EQ(ins(ch, kTVol, kLShape, 2), 0);  // square: +1 for the first half
  ASSERT_EQ(ins(ch, kTVol, kLAmt, -1.f), 0); // inverted: factor 0 while square is +1
  ASSERT_EQ(ins(ch, kTVol, kLSpeed, lfoFree(0.5)), 0);  // first half lasts 48000 frames
  ASSERT_EQ(ins(ch, kTVol, kLDelay, shortT(0.1)), 0);
  ASSERT_EQ(ins(ch, kTVol, kLAttack, shortT(0.1)), 0);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(20000);
  auto at = [&](int f) { return out[static_cast<size_t>(f) * 2] / peak; };
  EXPECT_NEAR(at(2400), 1.0, 1e-4);   // delay: no modulation
  EXPECT_NEAR(at(7200), 0.5, 1e-2);   // half depth
  EXPECT_NEAR(at(12000), 0.0, 1e-4);  // full depth
}

TEST_F(SamplerIns, GlobalLfoKeepsChannelPhasePerNoteResets) {
  for (int global : {0, 1}) {
    MusianEngine* e = open();
    const int ch = musian_add_channel(e, wav(6000, [](int64_t) { return 0.5f; }, "dcg.wav").c_str());
    ASSERT_GT(ch, 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kLAmt, 1.f), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kLSpeed, lfoFree(48000.0 / 19200.0)), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kLGlobal, static_cast<float>(global)), 0);
    ASSERT_EQ(setNotes(e, ch, {{0, 12, 72, 1.f}, {96, 12, 72, 1.f}}), 0);
    musian_play(e);
    const auto out = render(e, 30000);
    const double peak = kVol * 0.5;
    EXPECT_NEAR(out[1 * 2] / peak, 0.5, 2e-3);
    // Second note at 24000: per note phase 0 again; global phase 24000/19200 = 1.25 -> peak.
    EXPECT_NEAR(out[24001 * 2] / peak, global ? 1.0 : 0.5, 2e-3) << global;
    musian_destroy(e);
  }
}

TEST_F(SamplerIns, LfoTempoSyncFollowsBpm) {
  const int ch = dc(kRate, 0.5f);
  const double peak = kVol * 0.5;
  ASSERT_EQ(ins(ch, kTVol, kLAmt, 1.f), 0);
  ASSERT_EQ(ins(ch, kTVol, kLTempo, 1), 0);
  ASSERT_EQ(ins(ch, kTVol, kLSpeed, 5.f / 7.f), 0);  // 8 bars * 128^-v = 1/4 bar = 1 beat
  for (double bpm : {120.0, 60.0}) {
    ASSERT_EQ(musian_set_bpm(eng_, bpm), 0);
    render(16);
    ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
    const auto out = render(30000);
    const int quarter = static_cast<int>(kRate * 60.0 / bpm / 4.0);
    EXPECT_NEAR(out[static_cast<size_t>(quarter + 1) * 2] / peak, 1.0, 2e-3) << bpm;
    render(48000);
  }
}

TEST_F(SamplerIns, PanLfoIsBoundedAutopan) {
  const int ch = dc(kRate, 0.5f);
  ASSERT_EQ(ins(ch, kTPan, kLAmt, 1.f), 0);
  ASSERT_EQ(ins(ch, kTPan, kLSpeed, lfoFree(4.0)), 0);
  ASSERT_EQ(musian_set_channel_pan(eng_, ch, 0.5f), 0);  // clamped at the right edge
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(24000);
  const float maxG = kVol * std::sqrt(2.f) * 0.5f + 1e-5f;
  float lo = 1, hi = 0;
  for (int f = 0; f < 24000; ++f) {
    ASSERT_TRUE(std::isfinite(out[f * 2]) && std::isfinite(out[f * 2 + 1]));
    ASSERT_GE(out[f * 2], -1e-6f);
    ASSERT_LE(out[f * 2], maxG);
    ASSERT_LE(out[f * 2 + 1], maxG);
    lo = std::min(lo, out[f * 2]);
    hi = std::max(hi, out[f * 2]);
  }
  EXPECT_LT(lo, 1e-4f);  // fully right at some point
  EXPECT_GT(hi, kVol * 0.5f * 0.99f);  // reaches centre and beyond to the left
}

TEST_F(SamplerIns, FilterTypesAttenuateTheExpectedBand) {
  const int lo = sine(100, 20000, "s100.wav"), mid = sine(632.5, 20000, "s632.wav"), hi = sine(10000, 20000, "s10k.wav");
  auto measure = [&](int ch) {
    EXPECT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
    const auto out = render(20001);  // the voice ends with the sample
    return rms(out, 6000, 20000);
  };
  const double ref = kVol * 0.5 / std::sqrt(2.0);
  for (int type = 0; type < 8; ++type) {
    for (int ch : {lo, mid, hi}) {
      ASSERT_EQ(ins(ch, kTFilter, 0, 0.5f), 0);  // 20 * 1000^0.5 = 632 Hz
      ASSERT_EQ(ins(ch, kTFilter, 2, static_cast<float>(type)), 0);
    }
    const double l = measure(lo) / ref, m = measure(mid) / ref, h = measure(hi) / ref;
    switch (type) {
      case 2:  // band pass
        EXPECT_LT(l, 0.5) << type;
        EXPECT_GT(m, 0.8) << type;
        EXPECT_LT(h, 0.2) << type;
        break;
      case 3:  // high pass
        EXPECT_LT(l, 0.1) << type;
        EXPECT_GT(h, 0.9) << type;
        break;
      case 4:  // notch
        EXPECT_GT(l, 0.85) << type;
        EXPECT_LT(m, 0.1) << type;
        EXPECT_GT(h, 0.9) << type;
        break;
      default:  // low pass variants
        EXPECT_GT(l, 0.85) << type;
        EXPECT_LT(h, 0.02) << type;
        break;
    }
  }
}

TEST_F(SamplerIns, FullResonanceWithFastModulationStaysFinite) {
  const int ch = noise(kRate / 2);
  ASSERT_EQ(ins(ch, kTFilter, 0, 0.f), 0);
  ASSERT_EQ(ins(ch, kTFilter, 1, 1.f), 0);
  ASSERT_EQ(ins(ch, kTModX, kOn, 1), 0);
  ASSERT_EQ(ins(ch, kTModX, kAttack, 0), 0);
  ASSERT_EQ(ins(ch, kTModX, kDecay, longT(0.01)), 0);
  ASSERT_EQ(ins(ch, kTModX, kSustain, 0.f), 0);
  ASSERT_EQ(ins(ch, kTModX, kAmt, 1.f), 0);
  ASSERT_EQ(ins(ch, kTModX, kLAmt, 1.f), 0);
  ASSERT_EQ(ins(ch, kTModX, kLSpeed, 1.f), 0);  // 20 Hz
  ASSERT_EQ(ins(ch, kTModY, kLAmt, -1.f), 0);
  ASSERT_EQ(ins(ch, kTModY, kLSpeed, 1.f), 0);
  for (int type = 0; type < 8; ++type) {
    ASSERT_EQ(ins(ch, kTFilter, 2, static_cast<float>(type)), 0);
    ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
    const auto out = render(kRate / 2 + 1000);
    for (size_t i = 0; i < out.size(); ++i) {
      ASSERT_TRUE(std::isfinite(out[i])) << type << " " << i;
      ASSERT_LT(std::fabs(out[i]), 50.f) << type << " " << i;
    }
  }
}

TEST_F(SamplerIns, TempoChangeMidNoteIsSmooth) {
  const int ch = dc(4 * kRate, 0.5f);
  ASSERT_EQ(ins(ch, kTVol, kOn, 1), 0);
  ASSERT_EQ(ins(ch, kTVol, kEnvTempo, 1), 0);
  ASSERT_EQ(ins(ch, kTVol, kAttack, longT(4.0)), 0);  // 4 beats
  ASSERT_EQ(ins(ch, kTPan, kLAmt, 0.5f), 0);
  ASSERT_EQ(ins(ch, kTPan, kLTempo, 1), 0);
  ASSERT_EQ(ins(ch, kTPan, kLSpeed, 5.f / 7.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96 * 6, 72, 1.f}}), 0);
  musian_play(eng_);
  auto a = render(30000);
  ASSERT_EQ(musian_set_bpm(eng_, 90.0), 0);
  auto b = render(30000);
  a.insert(a.end(), b.begin(), b.end());
  double maxStep = 0;
  for (size_t f = 1; f < a.size() / 2; ++f)
    for (int s = 0; s < 2; ++s)
      maxStep = std::max(maxStep, std::fabs(static_cast<double>(a[f * 2 + s]) - a[(f - 1) * 2 + s]));
  EXPECT_LT(maxStep, 5e-4);
  // Attack slowed down: at 120 BPM 4 beats = 96000 frames; level keeps rising.
  EXPECT_GT(a[59999 * 2 + 0] + a[59999 * 2 + 1], a[29999 * 2] + a[29999 * 2 + 1]);
}

TEST_F(SamplerIns, BlockSizeIndependentWithAllFeatures) {
  const std::string path = wav(30000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 220.0 * i / kRate)) +
                                                              0.1f * static_cast<float>(std::sin(2 * kPi * 3100.0 * i / kRate)); },
                               "mix.wav");
  std::vector<uint64_t> hashes;
  for (int block : {509, 64, 1001, 7}) {
    MusianEngine* e = open();
    const int ch = musian_add_channel(e, path.c_str());
    ASSERT_GT(ch, 0);
    auto p = [&](int t, int q, float v) { ASSERT_EQ(musian_channel_ins_param(e, ch, t, q, v), 0) << t << " " << q; };
    for (int t = kTVol; t <= kTPitch; ++t) {
      p(t, kOn, 1);
      p(t, kAttack, 0.2f);
      p(t, kDecay, 0.3f);
      p(t, kSustain, 0.4f);
      p(t, kRelease, 0.25f);
      p(t, kTD, 0.3f);
      p(t, kAmt, t == kTPitch ? 0.1f : -0.5f);
    }
    p(kTModX, kEnvTempo, 1);
    for (int t = kTPan; t <= kTPitch; ++t) {
      p(t, kLAmt, 0.3f);
      p(t, kLSpeed, 0.6f);
      p(t, kLShape, static_cast<float>(t % 3));
      p(t, kLDelay, 0.2f);
      p(t, kLAttack, 0.2f);
    }
    p(kTModY, kLGlobal, 1);
    p(kTPitch, kLTempo, 1);
    p(kTFilter, 0, 0.8f);
    p(kTFilter, 1, 0.7f);
    p(kTFilter, 2, 6);
    ASSERT_EQ(setNotes(e, ch, {{0, 30, 72, 1.f}, {24, 50, 79, 0.6f}, {96, 24, 60, 0.9f}, {150, 100, 84, 0.5f}}), 0);
    musian_play(e);
    hashes.push_back(hash(render(e, 96000, block)));
    musian_destroy(e);
  }
  for (size_t i = 1; i < hashes.size(); ++i) EXPECT_EQ(hashes[i], hashes[0]) << i;
}

TEST_F(SamplerIns, MonoPortaRetriggersEnvelopes) {
  const int ch = dc(4 * kRate, 0.5f);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 11, 1.f), 0);   // mono
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 12, 1.f), 0);   // porta
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 13, 100.f), 0); // slide
  ASSERT_EQ(ins(ch, kTVol, kOn, 1), 0);
  ASSERT_EQ(ins(ch, kTVol, kAttack, longT(0.1)), 0);
  ASSERT_EQ(setNotes(ch, {{0, 192, 72, 1.f}, {96, 96, 74, 1.f}}), 0);
  musian_play(eng_);
  const auto out = render(40000);
  const double peak = kVol * 0.5;
  EXPECT_NEAR(out[20000 * 2] / peak, 1.0, 1e-3);          // first note fully open
  EXPECT_NEAR(out[(24000 + 2400) * 2] / peak, 0.5, 2e-2);  // new attack from 0
}

TEST_F(SamplerIns, ModXModYAutomationKinds) {
  const int ch = sine(10000, 4 * kRate, "s10k.wav");
  EXPECT_EQ(musian_automation_create(eng_, 8, 999, 0, 0), -1);
  EXPECT_EQ(musian_automation_create(eng_, 9, 999, 0, 0), -1);
  const int tr = musian_add_track(eng_);
  ASSERT_GT(tr, 0);
  const int idX = musian_automation_create(eng_, 8, ch, 0, 0);
  const int idY = musian_automation_create(eng_, 9, ch, 0, 0);
  ASSERT_GT(idX, 0);
  ASSERT_GT(idY, 0);
  const float t[1] = {0}, vx[1] = {0.25f}, vy[1] = {0.6f};
  ASSERT_EQ(musian_automation_set_points(eng_, idX, t, vx, nullptr, nullptr, 1), 0);
  ASSERT_EQ(musian_automation_set_points(eng_, idY, t, vy, nullptr, nullptr, 1), 0);
  ASSERT_GT(musian_add_automation_clip(eng_, tr, idX, 0, 960000, 0), 0);
  const int tr2 = musian_add_track(eng_);
  ASSERT_GT(musian_add_automation_clip(eng_, tr2, idY, 0, 960000, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  render(512);
  EXPECT_FLOAT_EQ(insGet(ch, kTFilter, 0), 0.25f);
  EXPECT_FLOAT_EQ(insGet(ch, kTFilter, 1), 0.6f);
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(20000);
  EXPECT_LT(rms(out, 8000, 20000), kVol * 0.5 * 0.01);  // 10 kHz gone at ~112 Hz cutoff
  ASSERT_EQ(musian_automation_delete(eng_, idX), 0);
  ASSERT_EQ(musian_automation_delete(eng_, idY), 0);
  EXPECT_FLOAT_EQ(insGet(ch, kTFilter, 0), 1.f);
  EXPECT_FLOAT_EQ(insGet(ch, kTFilter, 1), 0.f);
}

// Review focus 1: release + 10 ms cut/steal fade overlap stays smooth.
TEST_F(SamplerIns, VolumeEnvelopeStepsWithCutGroupAndStealDoNotClick) {
  for (int mode : {0, 1}) {  // 0 cut group (cuts itself), 1 max voices 1
    MusianEngine* e = open();
    const int ch = musian_add_channel(e, wav(kRate, [](int64_t) { return 0.5f; }, "dcs.wav").c_str());
    ASSERT_GT(ch, 0);
    if (mode == 0) {
      ASSERT_EQ(musian_channel_sampler_param(e, ch, 14, 1.f), 0);
      ASSERT_EQ(musian_channel_sampler_param(e, ch, 15, 1.f), 0);
    } else {
      ASSERT_EQ(musian_channel_sampler_param(e, ch, 10, 1.f), 0);
    }
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kOn, 1), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kAttack, longT(0.01)), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kRelease, longT(0.05)), 0);
    for (int st = 0; st < 16; ++st) ASSERT_EQ(musian_set_step(e, ch, st, 1), 0);
    musian_play(e);
    const auto out = render(e, 6000 * 8);
    const double peak = kVol * 0.5;
    double maxStep = 0;
    for (size_t f = 1; f < out.size() / 2; ++f) {
      ASSERT_LE(out[f * 2], peak * 1.01) << mode << " " << f;  // never doubled (crossfade sums to ~1)
      maxStep = std::max(maxStep, std::fabs(static_cast<double>(out[f * 2]) - out[(f - 1) * 2]));
    }
    EXPECT_LT(maxStep, 3.0 * peak / 480.0) << mode;  // no faster than a 10 ms ramp (x3)
    // After a step boundary the old voice fades monotonically: total stays above
    // the new attack alone and drops smoothly back to the sustained level.
    EXPECT_NEAR(out[(6000 + 1000) * 2] / peak, 1.0, 1e-3) << mode;
    musian_destroy(e);
  }
}

TEST_F(SamplerIns, FilterPerfSixteenSvfVoices) {
  const int ch = noise(kRate);
  ASSERT_EQ(ins(ch, kTFilter, 2, 6), 0);
  ASSERT_EQ(ins(ch, kTFilter, 0, 0.5f), 0);
  ASSERT_EQ(ins(ch, kTFilter, 1, 0.5f), 0);
  ASSERT_EQ(ins(ch, kTModX, kLAmt, 0.5f), 0);
  ASSERT_EQ(ins(ch, kTModX, kLSpeed, 1.f), 0);
  for (int i = 0; i < 16; ++i) ASSERT_EQ(musian_preview_note(eng_, ch, 60 + i, 1.f), 0);
  std::vector<float> buf(512 * 2);
  musian_render_offline(eng_, buf.data(), 512);
  const auto t0 = std::chrono::steady_clock::now();
  for (int b = 0; b < 50; ++b) musian_render_offline(eng_, buf.data(), 512);
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 50;
  std::printf("[ bench ] 16 sampler voices, SVF LP + LFO, 512 frames: %.3f ms/block\n", ms);
#ifdef NDEBUG
  const double limit = 2.0;
#else
  const double limit = 20.0;  // unoptimised builds / loaded machines
#endif
  EXPECT_LT(ms, limit);
}

// Final review 1: volume env release 0 still honours the declick-out ramp.
TEST_F(SamplerIns, VolumeEnvReleaseHonoursDeclickOut) {
  const int outMs[6] = {0, 10, 10, 20, 100, 200};
  for (int mode = 0; mode < 6; ++mode) {
    MusianEngine* e = open();
    const int ch = musian_add_channel(e, wav(kRate, [](int64_t) { return 0.5f; }, "dcd.wav").c_str());
    ASSERT_GT(ch, 0);
    ASSERT_EQ(musian_channel_sampler_param(e, ch, 5, static_cast<float>(mode)), 0);
    ASSERT_EQ(musian_channel_ins_param(e, ch, kTVol, kOn, 1), 0);
    ASSERT_EQ(musian_set_step(e, ch, 0, 1), 0);  // one-step note: off at 6000
    musian_play(e);
    const auto out = render(e, 6000 + 12000);
    const double peak = kVol * 0.5;
    const int64_t ramp = int64_t{outMs[mode]} * kRate / 1000;
    if (ramp == 0) {
      EXPECT_LE(lastNonZero(out), 6001) << mode;
    } else {
      double maxStep = 0;
      for (int64_t f = 5990; f < 6000 + ramp + 10; ++f)
        maxStep = std::max(maxStep, std::fabs(static_cast<double>(out[f * 2]) - out[(f - 1) * 2]));
      EXPECT_LT(maxStep, 1.5 * peak / static_cast<double>(ramp)) << mode;
      EXPECT_NEAR(static_cast<double>(lastNonZero(out)), 6000.0 + static_cast<double>(ramp), 3.0) << mode;
    }
    musian_destroy(e);
  }
}

// Final review 2: enabling the filter mid-note ramps from bypass.
TEST_F(SamplerIns, FilterEnabledMidNoteRampsFromBypass) {
  const int ch = sine(10000, kRate, "s10m.wav");
  ASSERT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  auto a = render(1018, 509);
  ASSERT_EQ(ins(ch, kTFilter, 0, 0.f), 0);  // cutoff to 20 Hz while playing
  auto b = render(2000, 509);
  a.insert(a.end(), b.begin(), b.end());
  // 10 kHz at full level moves ~0.4 per frame; a jump to 20 Hz would stop it at once.
  EXPECT_GT(std::fabs(a[1019 * 2]), 0.05f);
  EXPECT_LT(rms(a, 2500, 3018), kVol * 0.5 * 0.05);  // and it does close
}
