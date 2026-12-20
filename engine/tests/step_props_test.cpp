// Plan 21: per-step properties (Graph Editor data) through the C API.
#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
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
constexpr int64_t kFps = 6000;  // frames per step at 120 BPM, 48 kHz

MusianStepEx stepEx(bool on = true) {
  MusianStepEx s{};
  s.size = sizeof(MusianStepEx);
  s.version = MUSIAN_STEP_EX_VERSION;
  s.on = on ? 1 : 0;
  s.pitch = 72;
  s.velocity = 0.78f;
  s.release = 0.5f;
  return s;
}

class StepProps : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() /
           ("musian_stepprops_" + std::string(::testing::UnitTest::GetInstance()->current_test_info()->name()) +
            "_" + std::to_string(std::random_device{}()));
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
    EXPECT_EQ(musian_channel_sampler_param(eng_, ch, 5, 0.f), 0);  // declick none
    return ch;
  }
  static constexpr int64_t kRampLen = 400000;
  int ramp(const std::string& name = "ramp.wav") {
    return channel(kRampLen, [](int64_t i) { return static_cast<float>(i) / static_cast<float>(kRampLen); }, name);
  }
  int dc(int64_t frames, float v, const std::string& name) {
    return channel(frames, [v](int64_t) { return v; }, name);
  }
  int click(const std::string& name = "click.wav") { return dc(8, 0.5f, name); }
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
  // Frames where the left channel goes from zero to non-zero.
  static std::vector<int64_t> onsets(const std::vector<float>& out) {
    std::vector<int64_t> r;
    float prev = 0.f;
    for (size_t f = 0; f < out.size() / 2; ++f) {
      const float x = out[f * 2];
      if (prev == 0.f && x != 0.f) r.push_back(static_cast<int64_t>(f));
      prev = x;
    }
    return r;
  }
  static double rms(const std::vector<float>& out, int64_t from, int64_t to, int side = 0) {
    double s = 0;
    for (int64_t f = from; f < to; ++f) s += static_cast<double>(out[f * 2 + side]) * out[f * 2 + side];
    return std::sqrt(s / static_cast<double>(to - from));
  }
  static int64_t lastNonZero(const std::vector<float>& out) {
    for (int64_t f = static_cast<int64_t>(out.size() / 2) - 1; f >= 0; --f)
      if (out[f * 2] != 0.f) return f;
    return -1;
  }
  int setEx(int ch, int step, const MusianStepEx& s) { return musian_set_step_ex(eng_, ch, step, &s); }
  // Renders one step on a fresh sampler/synth with `s` and returns the output.
  std::vector<float> one(const MusianStepEx& s, bool synth, int64_t frames, const std::string& tag) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 120.0);
    const int ch = synth ? musian_add_synth_channel(eng_) : ramp("r" + tag + ".wav");
    EXPECT_GT(ch, 0);
    EXPECT_EQ(setEx(ch, 0, s), 0);
    musian_play(eng_);
    std::vector<float> out = render(frames);
    std::swap(e, eng_);
    musian_destroy(e);
    return out;
  }

  fs::path dir_;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

static_assert(sizeof(MusianStepEx) == 40, "MusianStepEx layout is part of the ABI");
static_assert(offsetof(MusianStepEx, velocity) == 8 && offsetof(MusianStepEx, release) == 12 &&
                  offsetof(MusianStepEx, fine_pitch) == 16 && offsetof(MusianStepEx, mod_x) == 20 &&
                  offsetof(MusianStepEx, mod_y) == 24 && offsetof(MusianStepEx, pan) == 28 &&
                  offsetof(MusianStepEx, shift) == 32 && offsetof(MusianStepEx, pitch) == 36 &&
                  offsetof(MusianStepEx, rep) == 37 && offsetof(MusianStepEx, on) == 38,
              "MusianStepEx offsets");

// Same fixture as note_props_test's golden: steps through the ex API with
// default properties reproduce it bit for bit.
TEST_F(StepProps, ExDefaultsEqualOldApiGolden) {
  std::vector<uint64_t> hs;
  for (int pass = 0; pass < 2; ++pass) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 120.0);
    musian_set_swing(eng_, 0.4f);
    const int a = dc(9000, 0.3f, "g" + std::to_string(pass) + ".wav");
    const int s = musian_add_synth_channel(eng_);
    for (int st : {0, 3, 4, 8, 11, 15}) {
      if (pass == 0) {
        EXPECT_EQ(musian_set_step(eng_, a, st, 1), 0);
        EXPECT_EQ(musian_set_step(eng_, s, st, 1), 0);
      } else {
        EXPECT_EQ(setEx(a, st, stepEx()), 0);
        EXPECT_EQ(setEx(s, st, stepEx()), 0);
      }
    }
    musian_play(eng_);
    hs.push_back(hash(render(2 * 96000)));
    std::swap(e, eng_);
    musian_destroy(e);
  }
  EXPECT_EQ(hs[0], hs[1]);
}

TEST_F(StepProps, ValidatesAndRoundTrips) {
  const int a = click();
  MusianStepEx s = stepEx();
  EXPECT_EQ(setEx(999, 0, s), -100);
  EXPECT_EQ(musian_set_step_ex(eng_, a, 0, nullptr), -1);
  EXPECT_EQ(setEx(a, 16, s), -1);  // beyond the pattern length
  EXPECT_EQ(musian_set_step_ex_in(eng_, 77, a, 0, &s), -1);
  auto bad = [&](auto mut) {
    MusianStepEx b = stepEx();
    mut(b);
    return setEx(a, 0, b);
  };
  EXPECT_EQ(bad([](MusianStepEx& b) { b.size = 39; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.version = 2; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.velocity = 1.1f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.release = -0.1f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.fine_pitch = 1.5f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.mod_x = NAN; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.mod_y = -2.f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.pan = 1.01f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.shift = 1.01f; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.pitch = 128; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.rep = 9; }), -1);
  EXPECT_EQ(bad([](MusianStepEx& b) { b.on = 2; }), -1);

  MusianStepEx out{};
  out.size = sizeof(MusianStepEx);
  out.version = MUSIAN_STEP_EX_VERSION;
  ASSERT_EQ(musian_get_step_ex_in(eng_, 1, a, 3, &out), 0);  // untouched: defaults, off
  EXPECT_EQ(out.on, 0);
  EXPECT_EQ(out.pitch, 72);
  EXPECT_EQ(out.velocity, 0.78f);
  EXPECT_EQ(out.release, 0.5f);
  s.pitch = 60;
  s.rep = 3;
  s.shift = 0.25f;
  s.pan = -0.5f;
  ASSERT_EQ(setEx(a, 3, s), 0);
  ASSERT_EQ(musian_get_step_ex_in(eng_, 1, a, 3, &out), 0);
  EXPECT_EQ(out.on, 1);
  EXPECT_EQ(out.pitch, 60);
  EXPECT_EQ(out.rep, 3);
  EXPECT_EQ(out.shift, 0.25f);
  EXPECT_EQ(out.pan, -0.5f);
  // The old API toggles on/off only and keeps the properties.
  ASSERT_EQ(musian_set_step(eng_, a, 3, 0), 0);
  ASSERT_EQ(musian_get_step_ex_in(eng_, 1, a, 3, &out), 0);
  EXPECT_EQ(out.on, 0);
  EXPECT_EQ(out.pitch, 60);
  EXPECT_EQ(musian_get_step_ex_in(eng_, 1, 999, 3, &out), -100);
  out.size = 0;
  EXPECT_EQ(musian_get_step_ex_in(eng_, 1, a, 3, &out), -1);
}

TEST_F(StepProps, PitchAndFinePitchResample) {
  MusianStepEx s = stepEx();
  const auto base = one(s, false, 3000, "b");
  s.pitch = 84;
  const auto oct = one(s, false, 3000, "o");
  s.pitch = 72;
  s.fine_pitch = 0.5f;
  const auto fine = one(s, false, 3000, "f");
  const double slope0 = base[2000 * 2] - base[1000 * 2];
  EXPECT_NEAR((oct[2000 * 2] - oct[1000 * 2]) / slope0, 2.0, 1e-3);
  EXPECT_NEAR((fine[2000 * 2] - fine[1000 * 2]) / slope0, std::exp2(50.0 / 1200.0), 1e-3);
}

TEST_F(StepProps, VelocityScalesSamplerAndSynth) {
  MusianStepEx s = stepEx();
  const auto b = one(s, false, 3000, "b");
  s.velocity = 0.39f;
  const auto h = one(s, false, 3000, "h");
  EXPECT_NEAR(h[2000 * 2] / b[2000 * 2], 0.5, 1e-4);  // sampler: velocity / 0.78
  MusianStepEx t = stepEx();
  const auto sb = one(t, true, 6000, "sb");
  t.velocity = 0.39f;
  const auto sh = one(t, true, 6000, "sh");
  t.velocity = 1.f;
  const auto sf = one(t, true, 6000, "sf");
  // Synth: monotonic in velocity (its own velocity curve, not linear gain).
  EXPECT_LT(rms(sh, 500, 5000), 0.8 * rms(sb, 500, 5000));
  EXPECT_GT(rms(sf, 500, 5000), 1.1 * rms(sb, 500, 5000));
}

TEST_F(StepProps, ReleaseModAndPanOnSynth) {
  MusianStepEx t = stepEx();
  const auto base = one(t, true, 48000, "b");
  t.release = 1.f;
  const auto longer = one(t, true, 48000, "r");
  EXPECT_GT(lastNonZero(longer), lastNonZero(base) + 1000);
  t = stepEx();
  t.mod_x = -1.f;  // filter cutoff down
  const auto dark = one(t, true, 6000, "x");
  EXPECT_LT(rms(dark, 500, 5000), rms(base, 500, 5000));
  t = stepEx();
  t.mod_y = 1.f;
  const auto res = one(t, true, 6000, "y");
  EXPECT_NE(hash(res), hash(std::vector<float>(base.begin(), base.begin() + 12000)));
  t = stepEx();
  t.pan = 1.f;
  const auto right = one(t, true, 6000, "p");
  EXPECT_LT(rms(right, 500, 5000, 0), 0.05 * rms(right, 500, 5000, 1));
}

TEST_F(StepProps, PanOnSampler) {
  MusianStepEx s = stepEx();
  s.pan = -1.f;
  const auto out = one(s, false, 3000, "p");
  EXPECT_GT(std::abs(out[2000 * 2]), 0.f);
  EXPECT_EQ(out[2000 * 2 + 1], 0.f);
}

TEST_F(StepProps, ShiftDelaysOnsetAfterSwing) {
  const int a = click();
  musian_set_swing(eng_, 0.5f);
  MusianStepEx s = stepEx();
  s.shift = 0.5f;
  ASSERT_EQ(setEx(a, 0, s), 0);
  ASSERT_EQ(setEx(a, 1, s), 0);
  musian_play(eng_);
  const auto o = onsets(render(96000));
  ASSERT_EQ(o.size(), 2u);
  EXPECT_EQ(o[0], 3000);                 // 0 + 0.5 step
  EXPECT_EQ(o[1], 6000 + 1500 + 3000);   // step 1 + swing 0.25 step + shift
}

TEST_F(StepProps, RepEvenlySpacedInsideSwungShiftedStep140) {
  ASSERT_EQ(musian_set_bpm(eng_, 140.0), 0);
  const double fps = 48000.0 * 60.0 / 140.0 / 4.0;
  const int a = click();
  musian_set_swing(eng_, 0.6f);
  MusianStepEx s = stepEx();
  s.rep = 4;
  s.shift = 0.2f;
  ASSERT_EQ(setEx(a, 1, s), 0);
  musian_play(eng_);
  const auto o = onsets(render(static_cast<int64_t>(fps * 4)));
  // The swung, shifted step [on, on + 1 step) holds all 4 hits.
  const double on = fps + 0.6f * 0.5 * fps + static_cast<double>(0.2f) * fps;
  std::vector<int64_t> want;
  for (int k = 0; k < 4; ++k) {
    want.push_back(static_cast<int64_t>(std::floor(on + k * fps / 4 + 1e-9)));
    EXPECT_LT(want.back(), static_cast<int64_t>(on + fps));
  }
  EXPECT_EQ(o, want);
}

TEST_F(StepProps, RepOneAndZeroAreOneHit) {
  const int a = click();
  MusianStepEx s = stepEx();
  s.rep = 1;
  ASSERT_EQ(setEx(a, 0, s), 0);
  s.rep = 0;
  ASSERT_EQ(setEx(a, 2, s), 0);
  musian_play(eng_);
  const auto o = onsets(render(4 * kFps));
  ASSERT_EQ(o.size(), 2u);
  EXPECT_EQ(o[0], 0);
  EXPECT_EQ(o[1], 2 * kFps);
}

TEST_F(StepProps, SynthRepHitsAreShortNotes) {
  const int s = musian_add_synth_channel(eng_);
  MusianStepEx x = stepEx();
  x.rep = 2;
  ASSERT_EQ(setEx(s, 0, x), 0);
  musian_play(eng_);
  const auto out = render(4 * kFps);
  EXPECT_GT(rms(out, 100, 2900), 0.0);
  EXPECT_GT(rms(out, 3100, 5900), 0.0);
}

TEST_F(StepProps, ShiftPastPatternEndWrapsToNextPassOnly) {
  // 15 steps + 0.5 swing + 0.75 shift = 16.25 steps: FL plays it at the start
  // of the NEXT pass, never before the first one.
  auto scene = [&](int a) {
    musian_set_swing(eng_, 1.f);
    MusianStepEx s = stepEx();
    s.shift = 0.75f;
    EXPECT_EQ(setEx(a, 15, s), 0);
  };
  const int a = click();
  scene(a);
  musian_play(eng_);
  auto o = onsets(render(3 * 16 * kFps));
  EXPECT_EQ(o, (std::vector<int64_t>{16 * kFps + 1500, 32 * kFps + 1500}));
  // Seek mid-pattern (a fresh pass): the first wrap is played.
  musian_stop(eng_);
  ASSERT_EQ(musian_seek(eng_, 8 * kFps), 0);
  musian_play(eng_);
  o = onsets(render(16 * kFps));
  EXPECT_EQ(o, (std::vector<int64_t>{8 * kFps + 1500}));
}

TEST_F(StepProps, WrappedHitInSongClips) {
  const int a = click();
  musian_set_swing(eng_, 1.f);
  MusianStepEx s = stepEx();
  s.shift = 0.75f;
  ASSERT_EQ(setEx(a, 15, s), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(t, 0);
  const int64_t P = 16 * kFps;
  // Clip 1 at 0, offset 0, two passes; clip 2 at 4P starting mid-pattern
  // (offset P/2), 1.5 passes: its first wrap follows a played pattern end.
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 0, 2 * P, 0), 0);
  ASSERT_GT(musian_add_pattern_clip(eng_, t, 1, 4 * P, P, P / 2), 0);
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  musian_play(eng_);
  const auto o = onsets(render(6 * P));
  EXPECT_EQ(o, (std::vector<int64_t>{P + 1500, 4 * P + P / 2 + 1500}));
}

TEST_F(StepProps, PatternExportFromZeroSkipsWrappedHit) {
  const int a = click();
  musian_set_swing(eng_, 1.f);
  MusianStepEx s = stepEx();
  s.shift = 0.75f;
  ASSERT_EQ(setEx(a, 15, s), 0);
  ASSERT_EQ(musian_set_step(eng_, a, 4, 1), 0);
  const std::string path = (dir_ / "x.wav").string();
  ASSERT_EQ(musian_export_start(eng_, path.c_str(), 2, 2, 1, 1, 0), 0);  // one pattern pass, cut
  while (musian_export_state(eng_) == 1) std::this_thread::sleep_for(std::chrono::milliseconds(2));
  ASSERT_EQ(musian_export_state(eng_), 2);
  unsigned ch = 0, rate = 0;
  drwav_uint64 n = 0;
  float* d = drwav_open_file_and_read_pcm_frames_f32(path.c_str(), &ch, &rate, &n, nullptr);
  ASSERT_NE(d, nullptr);
  std::vector<float> out(d, d + n * ch);
  drwav_free(d, nullptr);
  EXPECT_EQ(onsets(out), (std::vector<int64_t>{4 * kFps}));
}

TEST_F(StepProps, ExportEqualsRealtimeAtOddBlockSizes) {
  std::vector<uint64_t> hs;
  for (int block : {509, 37, 1, 4096}) {
    MusianEngine* e = musian_create(kRate);
    std::swap(e, eng_);
    musian_set_bpm(eng_, 133.0);
    musian_set_swing(eng_, 0.3f);
    const int a = ramp("r" + std::to_string(block) + ".wav");
    const int s = musian_add_synth_channel(eng_);
    MusianStepEx x = stepEx();
    x.rep = 3;
    x.shift = 0.3f;
    x.pitch = 79;
    x.pan = 0.4f;
    x.mod_x = -0.3f;
    x.fine_pitch = 0.2f;
    x.velocity = 0.6f;
    x.release = 0.8f;
    for (int st : {1, 4, 7, 15}) {
      EXPECT_EQ(setEx(a, st, x), 0);
      EXPECT_EQ(setEx(s, st, x), 0);
    }
    musian_play(eng_);
    hs.push_back(hash(render(2 * 96000 + 3000, block)));
    std::swap(e, eng_);
    musian_destroy(e);
  }
  for (size_t i = 1; i < hs.size(); ++i) EXPECT_EQ(hs[i], hs[0]) << i;
}
