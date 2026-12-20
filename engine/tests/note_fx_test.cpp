#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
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
constexpr int kStep = 6000;  // frames per 1/16 at 120 BPM / 48 kHz
constexpr float kVol = 0.78f;
enum M {
  kLvlPan = 0, kLvlVol, kLvlModX, kLvlModY, kGate, kShift, kSwing, kArpDir, kArpSpeed, kArpGate, kArpRange,
  kArpChord, kArpRepeat, kEchoCount, kEchoTime, kEchoFb, kEchoPan, kEchoPingPong, kEchoModX, kEchoPitch,
  kKeyVol, kKeyPan, kKeyModX, kKeyModY, kVelVol, kVelPan, kVelModX, kVelModY, kCount
};
constexpr float kDefs[kCount] = {0, 1, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 1, 0, 3, 0.5f, 0, 0, 0, 0,
                                 0, 0, 0, 0, 1, 0, 0, 0};

struct N {
  int32_t start, len;
  uint8_t pitch;
  float vel;
};

class NoteFx : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_notefx_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) + "_" +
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
  // Constant 0.5 for one second, declick off: a voice's output is gain * 0.5 * vol.
  int dc(int64_t frames = kRate, float v = 0.5f, const std::string& name = "dc.wav") {
    const int ch = channel(frames, [v](int64_t) { return v; }, name);
    EXPECT_EQ(musian_channel_sampler_param(eng_, ch, 5, 0.f), 0);  // declick none
    return ch;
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
  // Same fixture as sampler_params_test (golden from before sampler params).
  uint64_t samplerFixture(const std::function<void(int, int)>& pre = {}) {
    const int a = channel(30000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 330.0 * i / kRate)); },
                          "sine.wav");
    const int b = channel(9000, [](int64_t) { return 0.3f; }, "dcfix.wav");
    EXPECT_EQ(setNotes(a, {{0, 30, 72, 1.f}, {24, 50, 79, 0.6f}, {96, 24, 60, 0.9f}, {150, 100, 84, 0.5f}}), 0);
    for (int s : {0, 3, 4, 8, 11, 15}) EXPECT_EQ(musian_set_step(eng_, b, s, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, b, -0.4f), 0);
    if (pre) pre(a, b);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }
  // Synth fixture: notes + steps on one synth channel, panned.
  uint64_t synthFixture(const std::function<void(int)>& pre = {}) {
    const int s = musian_add_synth_channel(eng_);
    EXPECT_GT(s, 0);
    EXPECT_EQ(setNotes(s, {{0, 30, 72, 1.f}, {24, 50, 79, 0.6f}, {96, 24, 60, 0.9f}, {150, 100, 84, 0.5f}}), 0);
    for (int st : {2, 5, 9, 13}) EXPECT_EQ(musian_set_step(eng_, s, st, 1), 0);
    EXPECT_EQ(musian_set_channel_pan(eng_, s, 0.3f), 0);
    if (pre) pre(s);
    musian_play(eng_);
    return hash(render(2 * 96000, 509));
  }


  int set(int ch, int param, float v) { return musian_channel_misc_param(eng_, ch, param, v); }
  float get(int ch, int param) { return musian_channel_misc_get(eng_, ch, param); }
  struct Pulse {
    int64_t start, len;
    float l, r;  // left/right level at the pulse's first frame
  };
  // Contiguous non-silent regions of the output.
  static std::vector<Pulse> pulses(const std::vector<float>& out) {
    std::vector<Pulse> ps;
    const int64_t frames = static_cast<int64_t>(out.size() / 2);
    for (int64_t f = 0; f < frames; ++f) {
      const bool on = out[f * 2] != 0.f || out[f * 2 + 1] != 0.f;
      const bool was = f > 0 && (out[(f - 1) * 2] != 0.f || out[(f - 1) * 2 + 1] != 0.f);
      if (on && !was) ps.push_back({f, 0, out[f * 2], out[f * 2 + 1]});
      if (on) ++ps.back().len;
    }
    return ps;
  }
  // Pitch of a pulse of a `base`-frame dc sample (root 72).
  static int pitchOf(const Pulse& p, int base) {
    return 72 + static_cast<int>(std::lround(12.0 * std::log2(static_cast<double>(base) / static_cast<double>(p.len))));
  }
  static std::vector<int64_t> starts(const std::vector<Pulse>& ps) {
    std::vector<int64_t> v;
    for (const Pulse& p : ps) v.push_back(p.start);
    return v;
  }
  static std::vector<int> pitches(const std::vector<Pulse>& ps, int base) {
    std::vector<int> v;
    for (const Pulse& p : ps) v.push_back(pitchOf(p, base));
    return v;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(NoteFx, SamplerDefaultsBitIdentical) { EXPECT_EQ(samplerFixture(), 0xab17ce02cd4e9790ull); }

TEST_F(NoteFx, SynthDefaultsBitIdentical) { EXPECT_EQ(synthFixture(), 0xd5ed2a6be475924bull); }

TEST_F(NoteFx, ExplicitDefaultsBitIdentical) {
  EXPECT_EQ(samplerFixture([this](int a, int b) {
    for (int ch : {a, b})
      for (int p = 0; p < kCount; ++p) ASSERT_EQ(set(ch, p, kDefs[p]), 0) << p;
  }), 0xab17ce02cd4e9790ull);
}

TEST_F(NoteFx, SynthExplicitDefaultsBitIdentical) {
  EXPECT_EQ(synthFixture([this](int s) {
    for (int p : {kLvlPan, kLvlVol, kGate, kShift, kSwing, kArpDir, kEchoCount, kKeyVol, kKeyPan, kVelVol, kVelPan})
      ASSERT_EQ(set(s, p, kDefs[p]), 0) << p;
  }), 0xd5ed2a6be475924bull);
}

TEST_F(NoteFx, ApiValidationAndDefaults) {
  const int ch = dc(1000);
  const int sy = musian_add_synth_channel(eng_);
  for (int p = 0; p < kCount; ++p) EXPECT_EQ(get(ch, p), kDefs[p]) << p;
  EXPECT_EQ(set(999, kGate, 0.f), -1);
  EXPECT_EQ(set(ch, kCount, 0.f), -2);
  EXPECT_EQ(set(ch, -1, 0.f), -2);
  EXPECT_TRUE(std::isnan(get(999, kGate)));
  EXPECT_TRUE(std::isnan(get(ch, kCount)));
  const float bad[][2] = {{kLvlPan, 1.1f}, {kLvlVol, 2.1f}, {kLvlVol, -0.1f}, {kGate, 1.1f}, {kShift, -0.1f},
                          {kSwing, 1.5f}, {kArpDir, 6.f}, {kArpDir, 1.5f}, {kArpSpeed, 0.2f}, {kArpSpeed, 17.f},
                          {kArpGate, 1.1f}, {kArpRange, 0.f}, {kArpRange, 5.f}, {kArpChord, 9.f},
                          {kArpRepeat, 0.f}, {kArpRepeat, 9.f}, {kEchoCount, 11.f}, {kEchoCount, 0.5f},
                          {kEchoTime, 17.f}, {kEchoFb, 1.1f}, {kEchoPan, -1.1f}, {kEchoPingPong, 0.5f},
                          {kEchoModX, 2.f}, {kEchoPitch, 13.f}, {kEchoPitch, 0.5f}, {kKeyVol, 1.1f},
                          {kVelModY, -1.1f}, {kGate, NAN}, {kShift, INFINITY}};
  for (const auto& b : bad) EXPECT_EQ(set(ch, static_cast<int>(b[0]), b[1]), -3) << b[0] << " " << b[1];
  const float good[][2] = {{kLvlPan, -1.f}, {kLvlVol, 2.f}, {kLvlModX, 0.5f}, {kLvlModY, -0.5f}, {kGate, 0.5f},
                           {kShift, 1.f}, {kSwing, 0.3f}, {kArpDir, 5.f}, {kArpSpeed, 0.25f}, {kArpGate, 0.f},
                           {kArpRange, 4.f}, {kArpChord, 8.f}, {kArpRepeat, 8.f}, {kEchoCount, 10.f},
                           {kEchoTime, 0.f}, {kEchoFb, 1.f}, {kEchoPan, 1.f}, {kEchoPingPong, 1.f},
                           {kEchoModX, -1.f}, {kEchoPitch, -12.f}, {kKeyVol, -1.f}, {kVelModY, 1.f}};
  for (const auto& g : good) {
    EXPECT_EQ(set(ch, static_cast<int>(g[0]), g[1]), 0) << g[0];
    EXPECT_EQ(get(ch, static_cast<int>(g[0])), g[1]) << g[0];
  }
  // Synth channels: everything except Mod X / Mod Y.
  for (int p : {kLvlModX, kLvlModY, kEchoModX, kKeyModX, kKeyModY, kVelModX, kVelModY}) {
    EXPECT_EQ(set(sy, p, 0.f), -2) << p;
    EXPECT_TRUE(std::isnan(get(sy, p))) << p;
  }
  EXPECT_EQ(set(sy, kArpDir, 1.f), 0);
  EXPECT_EQ(set(sy, kKeyPan, 0.5f), 0);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, ch), 0);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, 999), -1);
}

TEST_F(NoteFx, ShiftDelaysOnsetsAndGateCapsLength) {
  const int ch = dc(kRate);
  for (int s : {0, 4}) ASSERT_EQ(musian_set_step(eng_, ch, s, 1), 0);
  ASSERT_EQ(setNotes(ch, {{48, 48, 72, 1.f}}), 0);  // steps 2..4
  ASSERT_EQ(set(ch, kShift, 0.5f), 0);
  ASSERT_EQ(set(ch, kGate, 0.25f), 0);
  musian_play(eng_);
  const auto ps = pulses(render(16 * kStep));
  ASSERT_EQ(ps.size(), 3u);
  EXPECT_EQ(starts(ps), (std::vector<int64_t>{3000, 15000, 27000}));
  for (const Pulse& p : ps) EXPECT_EQ(p.len, 1500 - 1);  // the sampler stops on the note-off frame
}

TEST_F(NoteFx, ShiftNearOneWrapsIntoNextLoop) {
  const int ch = dc(500);
  ASSERT_EQ(musian_set_pattern_length(eng_, 4), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 3, 1), 0);
  ASSERT_EQ(set(ch, kShift, 1.f), 0);
  musian_play(eng_);
  EXPECT_EQ(starts(pulses(render(9 * kStep))), (std::vector<int64_t>{24000, 48000}));
}

TEST_F(NoteFx, ChannelSwingCombinesWithPatternSwingAsMax) {
  const int ch = dc(500);
  for (int s : {0, 1, 3}) ASSERT_EQ(musian_set_step(eng_, ch, s, 1), 0);
  ASSERT_EQ(setNotes(ch, {{24 * 5, 24, 72, 1.f}}), 0);  // notes never swing
  ASSERT_EQ(set(ch, kSwing, 1.f), 0);
  ASSERT_EQ(musian_set_swing(eng_, 0.5f), 0);
  musian_play(eng_);
  EXPECT_EQ(starts(pulses(render(6 * kStep))), (std::vector<int64_t>{0, 9000, 21000, 30000}));
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(set(ch, kSwing, 0.2f), 0);  // pattern 0.5 wins
  musian_seek(eng_, 0);
  musian_play(eng_);
  EXPECT_EQ(starts(pulses(render(6 * kStep))), (std::vector<int64_t>{0, 7500, 19500, 30000}));
}

// Review focus 1: 3-note chord, 1/16, range 2, up-down across a loop boundary.
TEST_F(NoteFx, ArpUpDownChordAcrossLoopBoundary) {
  const int ch = dc(600);
  ASSERT_EQ(musian_set_pattern_length(eng_, 4), 0);
  ASSERT_EQ(setNotes(ch, {{0, 96, 60, 1.f}, {0, 96, 64, 1.f}, {0, 96, 67, 1.f}}), 0);
  ASSERT_EQ(set(ch, kArpDir, 3.f), 0);
  ASSERT_EQ(set(ch, kArpRange, 2.f), 0);
  musian_play(eng_);
  const auto ps = pulses(render(12 * kStep));
  ASSERT_EQ(ps.size(), 12u);
  for (size_t i = 0; i < ps.size(); ++i) EXPECT_EQ(ps[i].start, static_cast<int64_t>(i) * kStep) << i;
  EXPECT_EQ(pitches(ps, 600), (std::vector<int>{60, 64, 67, 72, 76, 79, 76, 72, 67, 64, 60, 64}));
}

TEST_F(NoteFx, ArpDirectionsRepeatChordSpeedGate) {
  const int ch = dc(600);
  ASSERT_EQ(setNotes(ch, {{0, 24 * 16, 60, 1.f}, {0, 24 * 16, 64, 1.f}}), 0);
  ASSERT_EQ(set(ch, kArpDir, 2.f), 0);  // down
  musian_play(eng_);
  EXPECT_EQ(pitches(pulses(render(4 * kStep)), 600), (std::vector<int>{64, 60, 64, 60}));
  musian_stop(eng_);
  render(1000);
  ASSERT_EQ(set(ch, kArpDir, 4.f), 0);  // down-up
  ASSERT_EQ(set(ch, kArpChord, 1.f), 0);  // major on each: 60 64 67 68 71
  musian_seek(eng_, 0);
  musian_play(eng_);
  EXPECT_EQ(pitches(pulses(render(9 * kStep)), 600), (std::vector<int>{71, 68, 67, 64, 60, 64, 67, 68, 71}));
  musian_stop(eng_);
  render(1000);
  ASSERT_EQ(set(ch, kArpDir, 1.f), 0);  // up, repeat 2, half-step speed
  ASSERT_EQ(set(ch, kArpChord, 0.f), 0);
  ASSERT_EQ(set(ch, kArpRepeat, 2.f), 0);
  ASSERT_EQ(set(ch, kArpSpeed, 0.5f), 0);
  musian_seek(eng_, 0);
  musian_play(eng_);
  auto ps = pulses(render(3 * kStep));
  ASSERT_EQ(ps.size(), 6u);
  EXPECT_EQ(pitches(ps, 600), (std::vector<int>{60, 60, 64, 64, 60, 60}));
  EXPECT_EQ(starts(ps), (std::vector<int64_t>{0, 3000, 6000, 9000, 12000, 15000}));
  musian_stop(eng_);
  render(1000);
  ASSERT_EQ(set(ch, kArpGate, 0.1f), 0);  // 300 frames: shorter than the sample
  musian_seek(eng_, 0);
  musian_play(eng_);
  ps = pulses(render(3 * kStep));
  ASSERT_EQ(ps.size(), 6u);
  for (const Pulse& p : ps) EXPECT_EQ(p.len, 300 - 1);
}

TEST_F(NoteFx, ArpRandomIsDeterministicAndInSet) {
  auto run = [this](int block) {
    musian_destroy(eng_);
    eng_ = musian_create(kRate);
    musian_set_bpm(eng_, 120.0);
    const int ch = dc(600, 0.5f, "dc" + std::to_string(block) + ".wav");
    EXPECT_EQ(setNotes(ch, {{0, 24 * 32, 60, 1.f}, {0, 24 * 32, 64, 1.f}, {0, 24 * 32, 67, 1.f}}), 0);
    EXPECT_EQ(set(ch, kArpDir, 5.f), 0);
    musian_play(eng_);
    return pitches(pulses(render(24 * kStep, block)), 600);
  };
  const auto a = run(509), b = run(64);
  EXPECT_EQ(a, b);
  ASSERT_EQ(a.size(), 24u);
  bool varied = false;
  for (int p : a) {
    EXPECT_TRUE(p == 60 || p == 64 || p == 67) << p;
    varied = varied || p != a[0];
  }
  EXPECT_TRUE(varied);
}

TEST_F(NoteFx, ArpFollowsHeldSetChanges) {
  const int ch = dc(600);
  // A held steps 0..8, B joins at 2 and leaves at 6.
  ASSERT_EQ(setNotes(ch, {{0, 24 * 8, 60, 1.f}, {48, 24 * 4, 67, 1.f}}), 0);
  ASSERT_EQ(set(ch, kArpDir, 1.f), 0);
  musian_play(eng_);
  EXPECT_EQ(pitches(pulses(render(10 * kStep)), 600), (std::vector<int>{60, 60, 60, 67, 60, 67, 60, 60}));
}

TEST_F(NoteFx, EchoCountTimeFeedbackPingPongPitch) {
  const int ch = dc(1200);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 3.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 2.f), 0);
  ASSERT_EQ(set(ch, kEchoFb, 0.5f), 0);
  ASSERT_EQ(set(ch, kEchoPan, 1.f), 0);
  ASSERT_EQ(set(ch, kEchoPingPong, 1.f), 0);
  ASSERT_EQ(set(ch, kEchoPitch, 12.f), 0);
  musian_play(eng_);
  const auto ps = pulses(render(8 * kStep));
  ASSERT_EQ(ps.size(), 4u);
  EXPECT_EQ(starts(ps), (std::vector<int64_t>{0, 12000, 24000, 36000}));
  EXPECT_EQ(ps[0].len, 1200);
  EXPECT_EQ(ps[1].len, 600);
  EXPECT_EQ(ps[2].len, 300);
  EXPECT_EQ(ps[3].len, 150);
  EXPECT_NEAR(ps[0].l, 0.5f * kVol, 1e-5);
  EXPECT_NEAR(ps[0].r, 0.5f * kVol, 1e-5);
  // Echo 1: pan +1 (right only, x2 gain of equal power), 2: left, 3: right.
  const float s2 = 0.5f * kVol * std::sqrt(2.f);
  EXPECT_NEAR(ps[1].l, 0.f, 1e-5);
  EXPECT_NEAR(ps[1].r, s2 * 0.5f, 1e-5);
  EXPECT_NEAR(ps[2].l, s2 * 0.25f, 1e-5);
  EXPECT_NEAR(ps[2].r, 0.f, 1e-5);
  EXPECT_NEAR(ps[3].r, s2 * 0.125f, 1e-5);
}

TEST_F(NoteFx, EchoPanSpreadAndModXVariation) {
  const int ch = channel(1200, [](int64_t i) { return (i % 2) ? 0.5f : -0.5f; }, "nyq.wav");
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 5, 0.f), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 2.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 1.f), 0);
  ASSERT_EQ(set(ch, kEchoFb, 1.f), 0);
  ASSERT_EQ(set(ch, kEchoPan, -1.f), 0);  // no ping-pong: -0.5, -1
  ASSERT_EQ(set(ch, kEchoModX, -1.f), 0);  // cutoff falls per echo
  musian_play(eng_);
  const auto out = render(3 * kStep);
  auto energy = [&](int64_t f0, int ch01) {
    double e = 0;
    for (int64_t f = f0 + 200; f < f0 + 1100; ++f) e += std::fabs(out[f * 2 + ch01]);
    return e;
  };
  EXPECT_GT(energy(0, 0), 0.0);
  EXPECT_LT(energy(kStep, 0) + energy(kStep, 1), 0.5 * (energy(0, 0) + energy(0, 1)));  // filtered
  EXPECT_NEAR(energy(2 * kStep, 1), 0.0, 1e-6);  // pan -1: left only
  EXPECT_GT(energy(kStep, 0), energy(kStep, 1));  // pan -0.5
}

TEST_F(NoteFx, FatModeStacksCopies) {
  const int ch = dc(1200);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 2.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 0.f), 0);
  ASSERT_EQ(set(ch, kEchoFb, 0.5f), 0);
  ASSERT_EQ(set(ch, kEchoPitch, 12.f), 0);
  musian_play(eng_);
  const auto out = render(kStep);
  EXPECT_NEAR(out[0], 0.5f * kVol * 1.75f, 1e-5);   // 1 + 0.5 + 0.25
  EXPECT_NEAR(out[400 * 2], 0.5f * kVol * 1.5f, 1e-5);  // the +24 copy (300 frames) ended
  EXPECT_NEAR(out[800 * 2], 0.5f * kVol, 1e-5);       // only the original
}

TEST_F(NoteFx, StopAndSeekClearPendingEvents) {
  const int ch = dc(1200);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 5.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 4.f), 0);
  musian_play(eng_);
  render(kStep);
  musian_stop(eng_);
  EXPECT_TRUE(pulses(render(30 * kStep)).empty());
  // Seek: the echoes of the note before the jump never sound.
  musian_seek(eng_, 0);
  musian_play(eng_);
  render(kStep);
  musian_seek(eng_, 8 * kStep);  // no step there
  const auto ps = pulses(render(7 * kStep));
  EXPECT_TRUE(ps.empty());
}

// Sample-accurate for any block size. Sampler voices sum in slot order, and a
// voice ending inside a long block still holds its slot when the next note
// starts there, so outputs agree to float rounding (not bit for bit).
TEST_F(NoteFx, RenderIndependentOfBlockSize) {
  auto run = [this](int block) {
    musian_destroy(eng_);
    eng_ = musian_create(kRate);
    musian_set_bpm(eng_, 133.0);
    const int ch = channel(9000, [](int64_t i) { return 0.4f * static_cast<float>(std::sin(i * 0.05)); },
                           "s" + std::to_string(block) + ".wav");
    const int sy = musian_add_synth_channel(eng_);
    for (int c : {ch, sy}) {
      EXPECT_EQ(setNotes(c, {{0, 70, 60, 0.9f}, {10, 50, 67, 0.7f}, {100, 40, 72, 1.f}}), 0);
      for (int s : {1, 6, 11}) EXPECT_EQ(musian_set_step(eng_, c, s, 1), 0);
      EXPECT_EQ(set(c, kShift, 0.3f), 0);
      EXPECT_EQ(set(c, kArpDir, 5.f), 0);
      EXPECT_EQ(set(c, kArpSpeed, 0.75f), 0);
      EXPECT_EQ(set(c, kArpRange, 2.f), 0);
      EXPECT_EQ(set(c, kEchoCount, 4.f), 0);
      EXPECT_EQ(set(c, kEchoTime, 1.5f), 0);
      EXPECT_EQ(set(c, kEchoPan, 0.6f), 0);
      EXPECT_EQ(set(c, kEchoPingPong, 1.f), 0);
    }
    musian_play(eng_);
    return render(3 * 96000, block);
  };
  const auto ref = run(509);
  double energy = 0;
  for (float x : ref) energy += std::fabs(x);
  EXPECT_GT(energy, 100.0);
  for (int block : {64, 4096, 7}) {
    const auto o = run(block);
    ASSERT_EQ(o.size(), ref.size());
    float mx = 0.f;
    for (size_t i = 0; i < o.size(); ++i) mx = std::max(mx, std::fabs(o[i] - ref[i]));
    EXPECT_LT(mx, 1e-5f) << block;
  }
}

// Review focus 2.
TEST_F(NoteFx, RingOverflowIsCounted) {
  const int ch = dc(200);
  for (int s = 0; s < 16; ++s) ASSERT_EQ(musian_set_step(eng_, ch, s, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 10.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 3.f), 0);
  ASSERT_EQ(set(ch, kEchoFb, 1.f), 0);
  musian_play(eng_);
  render(64 * kStep, 4096);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, ch), 0);  // dense pattern, default BPM: fits
  ASSERT_EQ(musian_set_pattern_length(eng_, 1), 0);
  ASSERT_EQ(set(ch, kEchoTime, 16.f), 0);
  ASSERT_EQ(set(ch, kArpDir, 1.f), 0);
  ASSERT_EQ(set(ch, kArpSpeed, 0.25f), 0);  // 4 arp notes per step x 11
  ASSERT_EQ(set(ch, kArpRange, 4.f), 0);
  render(200 * kStep, 4096);
  EXPECT_GT(musian_channel_notefx_dropped(eng_, ch), 0);
}

// Review focus 4.
TEST_F(NoteFx, TempoChangeRescalesPendingEvents) {
  const int ch = dc(600);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kEchoCount, 2.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 4.f), 0);  // 24000 frames at 120
  musian_play(eng_);
  auto out = render(kStep, kStep);
  ASSERT_EQ(musian_set_bpm(eng_, 60.0), 0);
  const auto rest = render(20 * kStep, 1000);
  out.insert(out.end(), rest.begin(), rest.end());
  // 18000 frames left of echo 1 become 36000; echo 2 another 48000 later.
  const auto ps = pulses(out);
  ASSERT_GE(ps.size(), 3u);
  EXPECT_EQ(ps[1].start, 6000 + 36000);
  EXPECT_EQ(ps[2].start, 6000 + 36000 + 48000);
}

// Review focus 5.
TEST_F(NoteFx, MonoAndCutGroupsApplyToGeneratedNotes) {
  const int ch = dc(kRate);
  ASSERT_EQ(setNotes(ch, {{0, 24 * 8, 60, 1.f}, {0, 24 * 8, 67, 1.f}}), 0);
  ASSERT_EQ(set(ch, kArpDir, 1.f), 0);
  ASSERT_EQ(set(ch, kArpGate, 1.f), 0);
  ASSERT_EQ(set(ch, kEchoCount, 2.f), 0);
  ASSERT_EQ(set(ch, kEchoTime, 0.4f), 0);  // never on an arp step: same-frame notes do not cut each other
  ASSERT_EQ(set(ch, kEchoFb, 1.f), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 11, 1.f), 0);  // mono
  musian_play(eng_);
  // Above one voice's level only while a cut voice fades (10 ms per new note).
  auto over = [](const std::vector<float>& o) {
    int c = 0;
    for (size_t f = 0; f < o.size() / 2; ++f) c += o[f * 2] > 0.5f * kVol * 1.01f;
    return c;
  };
  auto out = render(8 * kStep);
  EXPECT_LT(over(out), 24 * 480);
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 11, 0.f), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 14, 1.f), 0);  // cut group 1, cut by 1
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 15, 1.f), 0);
  musian_seek(eng_, 0);
  musian_play(eng_);
  out = render(8 * kStep);
  EXPECT_LT(over(out), 24 * 480);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 14, 0.f), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 15, 0.f), 0);
  musian_stop(eng_);
  render(kRate);
  musian_seek(eng_, 0);
  musian_play(eng_);
  EXPECT_GT(over(render(8 * kStep)), 24 * 480);  // without them the notes overlap
}

TEST_F(NoteFx, SamplerKeyAndVelocityTracking) {
  const int ch = dc(1200);
  ASSERT_EQ(setNotes(ch, {{0, 24, 84, 0.5f}, {48, 24, 72, 0.5f}}), 0);
  ASSERT_EQ(set(ch, kKeyVol, 1.f), 0);   // +12 = 1/4 of 4 octaves: x1.25
  ASSERT_EQ(set(ch, kVelVol, 0.f), 0);   // velocity ignored
  ASSERT_EQ(set(ch, kKeyPan, 1.f), 0);   // pan +0.25
  musian_play(eng_);
  const auto ps = pulses(render(4 * kStep));
  ASSERT_EQ(ps.size(), 2u);
  const double a = (0.25 + 1.0) * kPi / 4.0;
  EXPECT_NEAR(ps[0].l, 0.5 * 1.25 * kVol * std::sqrt(2.0) * std::cos(a), 1e-5);
  EXPECT_NEAR(ps[0].r, 0.5 * 1.25 * kVol * std::sqrt(2.0) * std::sin(a), 1e-5);
  EXPECT_NEAR(ps[1].l, 0.5 * kVol, 1e-5);
  // Velocity -> pan: velocity 0.5 is centre; Mod X tracking engages the filter.
  musian_stop(eng_);
  render(2000);
  ASSERT_EQ(set(ch, kKeyPan, 0.f), 0);
  ASSERT_EQ(set(ch, kVelPan, 1.f), 0);
  ASSERT_EQ(setNotes(ch, {{0, 24, 72, 1.f}}), 0);
  musian_seek(eng_, 0);
  musian_play(eng_);
  const auto p2 = pulses(render(2 * kStep));
  ASSERT_EQ(p2.size(), 1u);
  EXPECT_NEAR(p2[0].l, 0.f, 1e-5);  // velocity 1 = pan +1
}

TEST_F(NoteFx, SynthTrackingVolumeAndPan) {
  const int s = musian_add_synth_channel(eng_);
  ASSERT_EQ(setNotes(s, {{0, 48, 72, 0.3f}}), 0);
  musian_play(eng_);
  const auto quiet = render(2 * kStep);
  musian_stop(eng_);
  render(kRate);
  ASSERT_EQ(set(s, kVelVol, 0.f), 0);  // velocity 0.3 plays as 1
  ASSERT_EQ(set(s, kKeyPan, -1.f), 0);
  ASSERT_EQ(setNotes(s, {{0, 48, 120, 0.3f}}), 0);  // +48: pan -1
  musian_seek(eng_, 0);
  musian_play(eng_);
  const auto out = render(2 * kStep);
  double eq = 0, eL = 0, eR = 0;
  for (size_t f = 0; f < quiet.size() / 2; ++f) {
    eq += std::fabs(quiet[f * 2]) + std::fabs(quiet[f * 2 + 1]);
    eL += std::fabs(out[f * 2]);
    eR += std::fabs(out[f * 2 + 1]);
  }
  EXPECT_GT(eL, eq * 0.5);
  EXPECT_NEAR(eR, 0.0, 1e-6);
}

TEST_F(NoteFx, LevelsOffsetsAndAutomation) {
  const int ch = dc(kRate);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  ASSERT_EQ(set(ch, kLvlVol, 0.5f), 0);
  ASSERT_EQ(set(ch, kLvlPan, 1.f), 0);
  musian_play(eng_);
  auto out = render(1000);
  EXPECT_NEAR(out[100 * 2], 0.f, 1e-6);
  EXPECT_NEAR(out[100 * 2 + 1], 0.5f * kVol * 0.5f * std::sqrt(2.f), 1e-5);
  musian_stop(eng_);
  render(kRate);
  ASSERT_EQ(set(ch, kLvlPan, 0.f), 0);
  // Automation kinds 10 pan, 11 volume, 12 Mod X, 13 Mod Y.
  const int sy = musian_add_synth_channel(eng_);
  EXPECT_GT(musian_automation_create(eng_, 10, sy, 0, 0), 0);
  EXPECT_GT(musian_automation_create(eng_, 11, sy, 0, 0), 0);
  EXPECT_EQ(musian_automation_create(eng_, 12, sy, 0, 0), -1);
  EXPECT_EQ(musian_automation_create(eng_, 13, 999, 0, 0), -1);
  EXPECT_GT(musian_automation_create(eng_, 12, ch, 0, 0), 0);
  const int id = musian_automation_create(eng_, 11, ch, 0, 0);
  ASSERT_GT(id, 0);
  const float t[1] = {0.f}, v[1] = {0.125f};  // x0.25
  ASSERT_EQ(musian_automation_set_points(eng_, id, t, v, nullptr, nullptr, 1), 0);
  const int tr = musian_add_track(eng_);
  ASSERT_GT(musian_add_automation_clip(eng_, tr, id, 0, 960000, 0), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  const int pc = musian_add_pattern_clip(eng_, musian_add_track(eng_), 1, 0, 16 * kStep, 0);
  ASSERT_GT(pc, 0);
  musian_seek(eng_, 0);
  musian_play(eng_);
  out = render(1000);
  EXPECT_NEAR(out[500 * 2], 0.5f * kVol * 0.25f, 1e-5);
  EXPECT_NEAR(musian_channel_misc_get(eng_, ch, kLvlVol), 0.25f, 1e-6);  // live automated value
}


namespace {
// Largest frame-to-frame jump of either channel in [from, to).
float maxDelta(const std::vector<float>& o, int64_t from, int64_t to) {
  float m = 0.f;
  for (int64_t f = std::max<int64_t>(1, from); f < to; ++f)
    for (int c = 0; c < 2; ++c) m = std::max(m, std::fabs(o[f * 2 + c] - o[(f - 1) * 2 + c]));
  return m;
}
float sine100(int64_t i) { return 0.4f * static_cast<float>(std::sin(2 * kPi * 100.0 * i / kRate)); }
// A 100 Hz sine of 0.4 at volume 0.78 moves < 0.0041 per frame; a click is far larger.
constexpr float kSmooth = 0.01f;
}  // namespace

// Review: a gate far shorter than the declick-out / release still ends smoothly.
TEST_F(NoteFx, VeryShortGateEndsWithoutClick) {
  const int ch = channel(kRate, sine100, "sine100.wav");  // default declick (out 10 ms)
  ASSERT_EQ(setNotes(ch, {{0, 96, 72, 1.f}, {48, 24, 72, 1.f}}), 0);
  for (int s : {6, 9}) ASSERT_EQ(musian_set_step(eng_, ch, s, 1), 0);
  ASSERT_EQ(set(ch, kGate, 0.005f), 0);  // 30 frames
  musian_play(eng_);
  const auto o = render(16 * kStep);
  EXPECT_LT(maxDelta(o, 0, 16 * kStep), kSmooth);
  // Each note is gone within its 30 frames + 10 ms release.
  for (int64_t f = 9 * kStep + 30 + 481; f < 16 * kStep; ++f) ASSERT_EQ(o[f * 2], 0.f) << f;
}

TEST_F(NoteFx, StopAndSeekMidEchoArpWithoutClick) {
  const int ch = channel(kRate, sine100, "sine100.wav");
  const int sy = musian_add_synth_channel(eng_);
  // Synth (bright saw: jumps by design) hard left, sampler sine hard right: clicks measured on the right.
  ASSERT_EQ(musian_set_channel_pan(eng_, sy, -1.f), 0);
  ASSERT_EQ(musian_set_channel_pan(eng_, ch, 1.f), 0);
  for (int c : {ch, sy}) {
    ASSERT_EQ(setNotes(c, {{0, 24 * 16, 60, 1.f}, {0, 24 * 16, 67, 1.f}}), 0);
    ASSERT_EQ(set(c, kArpDir, 1.f), 0);
    ASSERT_EQ(set(c, kEchoCount, 4.f), 0);
    ASSERT_EQ(set(c, kEchoTime, 1.f), 0);
  }
  musian_play(eng_);
  auto a = render(3 * kStep + 1234);
  musian_seek(eng_, 8 * kStep);  // mid-echo: pending events dropped, sounding voices go on
  auto b = render(2 * kStep);
  a.insert(a.end(), b.begin(), b.end());
  const int64_t cut = 5 * kStep + 1234;
  musian_stop(eng_);  // mid-arp
  auto c = render(kRate);
  a.insert(a.end(), c.begin(), c.end());
  float mr = 0.f;
  for (size_t f = 3 * kStep + 1200; f < a.size() / 2; ++f) mr = std::max(mr, std::fabs(a[f * 2 + 1] - a[f * 2 - 1]));
  EXPECT_LT(mr, 0.05f);
  // The tail decays to silence and nothing new starts after stop.
  const int64_t end = static_cast<int64_t>(a.size() / 2);
  for (int64_t f = cut + kRate / 2; f < end; ++f) {
    ASSERT_NEAR(a[f * 2], 0.f, 1e-6f) << f;
    ASSERT_NEAR(a[f * 2 + 1], 0.f, 1e-6f) << f;
  }
}

TEST_F(NoteFx, SlotExhaustionReportedAndDefaultsFreeSlots) {
  std::vector<int> chs;
  for (int i = 0; i < 65; ++i) {
    const int ch = channel(200, [](int64_t) { return 0.1f; }, "c" + std::to_string(i) + ".wav");
    ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
    ASSERT_EQ(set(ch, kGate, 0.5f), 0);
    chs.push_back(ch);
    render(64);  // stopped: lets the snapshots publish
  }
  musian_play(eng_);
  render(kStep);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, chs[0]), 0);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, chs[64]), -2);
  // Channel 0 back to defaults: its slot frees, the 65th gets it next pattern loop.
  ASSERT_EQ(set(chs[0], kGate, 0.f), 0);
  render(17 * kStep);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, chs[64]), 0);
}

// Final review: refused-slot flags use full channel ids and clear on reset.
TEST_F(NoteFx, NoSlotFlagsFullIdsAndClearOnStop) {
  std::vector<int> full;
  for (int i = 0; i < 64; ++i) {
    const int s = musian_add_synth_channel(eng_);
    ASSERT_EQ(musian_set_step(eng_, s, 0, 1), 0);
    ASSERT_EQ(set(s, kGate, 0.5f), 0);
    full.push_back(s);
    render(64);
  }
  const int b = musian_add_synth_channel(eng_);
  int c = 0;
  while ((c = musian_add_synth_channel(eng_)) < b + 256) {
    ASSERT_GT(c, 0);
    ASSERT_EQ(musian_remove_channel(eng_, c), 0);
    render(16);
  }
  ASSERT_EQ(c, b + 256);
  for (int ch : {b, c}) {
    ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
    ASSERT_EQ(set(ch, kGate, 0.5f), 0);
    render(64);
  }
  musian_play(eng_);
  render(kStep);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, b), -2);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, c), -2);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, full[0]), 0);
  musian_stop(eng_);  // as New / Open do: NoteFx reset
  render(64);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, b), 0);
  EXPECT_EQ(musian_channel_notefx_dropped(eng_, c), 0);
}

// Final review: synth stop / seek with a pending echo tail. The synth plays
// one sine oscillator (no saw edges), so its own largest frame-to-frame step
// while notes play steadily is the reference; after the seek and the stop
// no step may exceed 1.5x that (a click would be a jump of the full level).
TEST_F(NoteFx, SynthStopAndSeekWithEchoTailWithoutClick) {
  const int sy = musian_add_synth_channel(eng_);
  ASSERT_EQ(musian_synth_param(eng_, sy, 0, 0.f), 0);   // osc 1 sine
  ASSERT_EQ(musian_synth_param(eng_, sy, 7, 0.f), 0);   // osc 2 level 0
  ASSERT_EQ(musian_synth_param(eng_, sy, 13, 0.f), 0);  // osc 3 level 0
  ASSERT_EQ(setNotes(sy, {{0, 24 * 2, 48, 1.f}, {24 * 4, 24 * 2, 55, 1.f}}), 0);
  ASSERT_EQ(set(sy, kEchoCount, 6.f), 0);
  ASSERT_EQ(set(sy, kEchoTime, 1.f), 0);
  ASSERT_EQ(set(sy, kEchoFb, 1.f), 0);
  render(2000);  // params settle (10 ms smoothing)
  musian_play(eng_);
  auto a = render(5 * kStep + 777);
  const float ref = maxDelta(a, 2000, static_cast<int64_t>(a.size() / 2));
  ASSERT_GT(ref, 0.f);
  musian_seek(eng_, 8 * kStep);  // echoes of both notes still pending
  auto b = render(kStep + 321);
  musian_stop(eng_);
  auto c = render(kRate);
  b.insert(b.end(), c.begin(), c.end());
  // Bridge the seek frame: last frame of a, then the rest.
  std::vector<float> d(a.end() - 2, a.end());
  d.insert(d.end(), b.begin(), b.end());
  EXPECT_LE(maxDelta(d, 1, static_cast<int64_t>(d.size() / 2)), ref * 1.5f);
  const int64_t end = static_cast<int64_t>(d.size() / 2);
  for (int64_t f = end - kRate / 4; f < end; ++f) ASSERT_NEAR(d[f * 2], 0.f, 1e-6f) << f;
}
