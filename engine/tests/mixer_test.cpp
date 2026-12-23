#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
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
constexpr float kChVol = 0.78f;  // channel default volume (center pan gain = volume)
using Fn = std::function<float(int64_t)>;

class MixerTest : public ::testing::Test {
 protected:
  void SetUp() override {
    dir_ = fs::temp_directory_path() / ("musian_mixer_test_" + std::to_string(std::random_device{}()));
    fs::create_directories(dir_);
    eng_ = musian_create(kRate);
    ASSERT_NE(eng_, nullptr);
  }
  void TearDown() override {
    musian_destroy(eng_);
    std::error_code ec;
    fs::remove_all(dir_, ec);
  }
  std::string wav(int64_t frames, const Fn& fl, const Fn& fr, int rate = kRate) {
    std::vector<float> data(static_cast<size_t>(frames * 2));
    for (int64_t i = 0; i < frames; ++i) {
      data[i * 2] = fl(i);
      data[i * 2 + 1] = fr(i);
    }
    drwav_data_format fmt{};
    fmt.container = drwav_container_riff;
    fmt.format = DR_WAVE_FORMAT_IEEE_FLOAT;
    fmt.channels = 2;
    fmt.sampleRate = static_cast<drwav_uint32>(rate);
    fmt.bitsPerSample = 32;
    const std::string path = (dir_ / ("w" + std::to_string(n_++) + ".wav")).string();
    drwav w;
    EXPECT_TRUE(drwav_init_file_write(&w, path.c_str(), &fmt, nullptr));
    drwav_write_pcm_frames(&w, static_cast<drwav_uint64>(frames), data.data());
    drwav_uninit(&w);
    return path;
  }
  int channel(MusianEngine* e, int64_t frames, const Fn& fl, const Fn& fr, int rate = kRate) {
    const int ch = musian_add_channel(e, wav(frames, fl, fr, rate).c_str());
    EXPECT_GT(ch, 0);
    return ch;
  }
  int dc(float v, int64_t frames = kRate) {
    return channel(eng_, frames, [v](int64_t) { return v; }, [v](int64_t) { return v; });
  }
  int dc2(float l, float r, int64_t frames = kRate) {
    return channel(eng_, frames, [l](int64_t) { return l; }, [r](int64_t) { return r; });
  }
  static Fn sine(double hz, double amp, int rate = kRate) {
    return [=](int64_t i) { return static_cast<float>(amp * std::sin(2 * kPi * hz * i / rate)); };
  }
  static std::vector<float> render(MusianEngine* e, int64_t frames, int block = 509) {
    std::vector<float> out(static_cast<size_t>(frames * 2), 0.f);
    for (int64_t f = 0; f < frames; f += block) {
      const int n = static_cast<int>(std::min<int64_t>(block, frames - f));
      musian_render_offline(e, out.data() + f * 2, n);
    }
    return out;
  }
  std::vector<float> render(int64_t frames, int block = 509) { return render(eng_, frames, block); }
  static double rms(const std::vector<float>& o, int side, int64_t from, int64_t to) {
    double s = 0;
    for (int64_t f = from; f < to; ++f) s += double(o[f * 2 + side]) * o[f * 2 + side];
    return std::sqrt(s / double(to - from));
  }

  fs::path dir_;
  int n_ = 0;
  MusianEngine* eng_ = nullptr;
};

}  // namespace

TEST_F(MixerTest, InvalidInsertIndex) {
  const int ch = dc(0.5f);
  EXPECT_EQ(musian_set_insert_volume(eng_, -1, 1.f), -1);
  EXPECT_EQ(musian_set_insert_volume(eng_, 65, 1.f), -1);
  EXPECT_EQ(musian_set_insert_pan(eng_, 65, 0.f), -1);
  EXPECT_EQ(musian_set_insert_mute(eng_, 65, 1), -1);
  EXPECT_EQ(musian_set_insert_solo(eng_, -1, 1), -1);
  EXPECT_EQ(musian_set_insert_stereo_sep(eng_, 65, 0.f), -1);
  EXPECT_EQ(musian_set_insert_phase_invert(eng_, 65, 1), -1);
  EXPECT_EQ(musian_set_insert_swap(eng_, 65, 1), -1);
  EXPECT_EQ(musian_set_insert_eq(eng_, 65, 0, 100.f, 0.f), -1);
  EXPECT_EQ(musian_set_insert_eq(eng_, 1, 3, 100.f, 0.f), -1);
  EXPECT_EQ(musian_set_insert_eq(eng_, 1, 0, 10.f, 0.f), -1);
  EXPECT_EQ(musian_set_insert_eq(eng_, 1, 0, 100.f, 19.f), -1);
  EXPECT_EQ(musian_set_insert_volume(eng_, 1, 1.3f), -1);
  EXPECT_EQ(musian_route_channel(eng_, ch, 65), -1);
  EXPECT_EQ(musian_route_channel(eng_, ch, -1), -1);
  EXPECT_EQ(musian_route_track(eng_, 1, 65), -1);
  EXPECT_EQ(musian_mixer_peaks(eng_, nullptr), -1);
  EXPECT_EQ(musian_set_insert_volume(eng_, 0, 1.f), 0);
  EXPECT_EQ(musian_set_insert_volume(eng_, 64, 1.f), 0);
  EXPECT_EQ(musian_route_channel(eng_, ch, 64), 0);
  EXPECT_LT(musian_route_channel(eng_, ch + 99, 1), 0);
}

TEST_F(MixerTest, ChannelRoutesToInsert) {
  const int a = dc(0.5f);
  const int b = dc(0.25f);
  ASSERT_EQ(musian_route_channel(eng_, a, 3), 0);
  ASSERT_EQ(musian_set_insert_volume(eng_, 3, 0.f), 0);
  musian_set_master_volume(eng_, 0.5f);
  musian_preview_channel(eng_, a);
  musian_preview_channel(eng_, b);
  const auto o = render(4800);
  for (int f = 960; f < 4800; ++f) {
    EXPECT_NEAR(o[f * 2], 0.25f * kChVol * 0.5f, 1e-5);
    EXPECT_NEAR(o[f * 2 + 1], 0.25f * kChVol * 0.5f, 1e-5);
  }
}

TEST_F(MixerTest, FaderAndPanApplied) {
  const int a = dc(0.5f);
  ASSERT_EQ(musian_route_channel(eng_, a, 2), 0);
  ASSERT_EQ(musian_set_insert_volume(eng_, 2, 0.5f), 0);
  ASSERT_EQ(musian_set_insert_pan(eng_, 2, 1.f), 0);
  musian_preview_channel(eng_, a);
  auto o = render(4800);
  EXPECT_NEAR(o[4000 * 2], 0.f, 1e-6);
  EXPECT_NEAR(o[4000 * 2 + 1], 0.5f * kChVol * 0.5f, 1e-5);
  ASSERT_EQ(musian_set_insert_pan(eng_, 2, -0.5f), 0);
  o = render(4800);
  EXPECT_NEAR(o[4000 * 2], 0.5f * kChVol * 0.5f, 1e-5);
  EXPECT_NEAR(o[4000 * 2 + 1], 0.5f * kChVol * 0.5f * 0.5f, 1e-5);
}

TEST_F(MixerTest, MuteRampsTenMs) {
  const int a = dc(0.5f);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  musian_preview_channel(eng_, a);
  render(2400);
  ASSERT_EQ(musian_set_insert_mute(eng_, 1, 1), 0);
  const auto o = render(960, 960);
  const float full = 0.5f * kChVol;
  EXPECT_GT(o[0], full * 0.9f);
  EXPECT_LT(o[240 * 2], full * 0.9f);  // ramping
  EXPECT_GT(o[240 * 2], 0.f);
  for (int f = 1; f < 960; ++f) EXPECT_LE(o[f * 2], o[(f - 1) * 2] + 1e-7f);
  for (int f = 480; f < 960; ++f) EXPECT_EQ(o[f * 2], 0.f);
  ASSERT_EQ(musian_set_insert_mute(eng_, 1, 0), 0);
  const auto u = render(960, 960);
  EXPECT_LT(u[0], full * 0.1f);
  EXPECT_NEAR(u[700 * 2], full, 1e-5);
}

TEST_F(MixerTest, SoloIsolatesInsert) {
  const int a = dc(0.1f);  // Master directly
  const int b = dc(0.2f);  // insert 4
  const int c = dc(0.4f);  // insert 3
  ASSERT_EQ(musian_route_channel(eng_, b, 4), 0);
  ASSERT_EQ(musian_route_channel(eng_, c, 3), 0);
  musian_preview_channel(eng_, a);
  musian_preview_channel(eng_, b);
  musian_preview_channel(eng_, c);
  auto o = render(2400);
  EXPECT_NEAR(o[2000 * 2], 0.7f * kChVol, 1e-5);
  ASSERT_EQ(musian_set_insert_solo(eng_, 3, 1), 0);
  o = render(2400);
  EXPECT_GT(o[100 * 2], 0.4f * kChVol + 1e-3f);  // still ramping (10 ms)
  EXPECT_NEAR(o[1000 * 2], 0.4f * kChVol, 1e-5);
  EXPECT_NEAR(o[2000 * 2 + 1], 0.4f * kChVol, 1e-5);
  ASSERT_EQ(musian_set_insert_solo(eng_, 3, 0), 0);
  o = render(2400);
  EXPECT_NEAR(o[2000 * 2], 0.7f * kChVol, 1e-5);
}

TEST_F(MixerTest, StereoSepMonoAndWide) {
  const int a = dc2(0.6f, 0.2f);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  ASSERT_EQ(musian_set_insert_stereo_sep(eng_, 1, -1.f), 0);
  musian_preview_channel(eng_, a);
  auto o = render(2400);
  for (int f = 960; f < 2400; ++f) EXPECT_NEAR(o[f * 2], o[f * 2 + 1], 1e-6);
  EXPECT_NEAR(o[2000 * 2], 0.4f * kChVol, 1e-5);
  ASSERT_EQ(musian_set_insert_stereo_sep(eng_, 1, 1.f), 0);
  o = render(2400);
  // mid 0.4, side 0.2 doubled -> L 0.8, R 0.0
  EXPECT_NEAR(o[2000 * 2], 0.8f * kChVol, 1e-5);
  EXPECT_NEAR(o[2000 * 2 + 1], 0.0f, 1e-5);
}

TEST_F(MixerTest, PhaseAndSwap) {
  const int a = dc2(0.5f, 0.2f);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  ASSERT_EQ(musian_set_insert_phase_invert(eng_, 1, 1), 0);
  musian_preview_channel(eng_, a);
  auto o = render(2400);
  EXPECT_NEAR(o[2000 * 2], -0.5f * kChVol, 1e-5);
  EXPECT_NEAR(o[2000 * 2 + 1], -0.2f * kChVol, 1e-5);
  ASSERT_EQ(musian_set_insert_phase_invert(eng_, 1, 0), 0);
  ASSERT_EQ(musian_set_insert_swap(eng_, 1, 1), 0);
  o = render(2400);
  EXPECT_NEAR(o[2000 * 2], 0.2f * kChVol, 1e-5);
  EXPECT_NEAR(o[2000 * 2 + 1], 0.5f * kChVol, 1e-5);
}

TEST_F(MixerTest, EqLowShelfBoostsBass) {
  const auto gainAt = [&](double hz) {
    MusianEngine* e = musian_create(kRate);
    const int ch = channel(e, 24000, sine(hz, 0.25), sine(hz, 0.25));  // ends before the wet run
    EXPECT_EQ(musian_route_channel(e, ch, 1), 0);
    musian_preview_channel(e, ch);
    const auto dry = render(e, 24000);
    EXPECT_EQ(musian_set_insert_eq(e, 1, 0, 100.f, 12.f), 0);
    musian_preview_channel(e, ch);
    const auto wet = render(e, 24000);
    musian_destroy(e);
    return rms(wet, 0, 9600, 24000) / rms(dry, 0, 9600, 24000);
  };
  EXPECT_NEAR(gainAt(100.0), 3.98, 0.398);
  EXPECT_NEAR(gainAt(5000.0), 1.0, 0.05);
}

TEST_F(MixerTest, EqExtremeStable) {
  for (int rate : {44100, 48000}) {
    MusianEngine* e = musian_create(rate);
    std::mt19937 rng(7);
    std::uniform_real_distribution<float> d(-0.9f, 0.9f);
    std::vector<float> noise(static_cast<size_t>(rate) * 10);
    for (float& v : noise) v = d(rng);
    const Fn f = [&](int64_t i) { return noise[static_cast<size_t>(i)]; };
    const int ch = channel(e, rate * 10, f, f, rate);
    ASSERT_EQ(musian_route_channel(e, ch, 1), 0);
    ASSERT_EQ(musian_set_insert_eq(e, 1, 0, 20.f, 18.f), 0);
    ASSERT_EQ(musian_set_insert_eq(e, 1, 1, 20000.f, 18.f), 0);
    ASSERT_EQ(musian_set_insert_eq(e, 1, 2, 20000.f, 18.f), 0);
    ASSERT_EQ(musian_set_insert_eq(e, 0, 2, 20000.f, 18.f), 0);
    musian_preview_channel(e, ch);
    const auto o = render(e, int64_t(rate) * 11, 512);
    float mx = 0.f;
    for (float v : o) {
      ASSERT_TRUE(std::isfinite(v));
      mx = std::max(mx, std::fabs(v));
    }
    EXPECT_LT(mx, 1000.f) << rate;  // up to +54 dB at 20 kHz (two inserts), no blow-up
    EXPECT_LT(std::fabs(o[o.size() - 2]), 1e-3f) << rate;  // decays after the noise ends
    musian_destroy(e);
  }
}

TEST_F(MixerTest, EqFlatIsBypassed) {
  const auto run = [&](bool touch) {
    MusianEngine* e = musian_create(kRate);
    const int ch = channel(e, kRate / 2, sine(440, 0.3), sine(220, 0.2));
    EXPECT_EQ(musian_route_channel(e, ch, 1), 0);
    if (touch) {
      for (int b = 0; b < 3; ++b) {
        EXPECT_EQ(musian_set_insert_eq(e, 1, b, 300.f, 6.f), 0);
        EXPECT_EQ(musian_set_insert_eq(e, 1, b, 2000.f, 0.f), 0);
      }
    }
    musian_preview_channel(e, ch);
    auto o = render(e, kRate / 2);
    musian_destroy(e);
    return o;
  };
  const auto a = run(false);
  const auto b = run(true);
  ASSERT_EQ(a.size(), b.size());
  EXPECT_EQ(std::memcmp(a.data(), b.data(), a.size() * sizeof(float)), 0);
}

TEST_F(MixerTest, PeaksReported) {
  const int a = channel(eng_, kRate / 2, sine(441, 0.5), sine(441, 0.5));
  ASSERT_EQ(musian_route_channel(eng_, a, 2), 0);
  ASSERT_EQ(musian_set_insert_volume(eng_, 2, 0.5f), 0);
  musian_preview_channel(eng_, a);
  float p[130];
  render(4800);
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);  // includes the initial 10 ms fader ramp
  render(4800);
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);
  EXPECT_NEAR(p[4], 0.5f * kChVol * 0.5f, 0.01f);
  EXPECT_NEAR(p[5], 0.5f * kChVol * 0.5f, 0.01f);
  EXPECT_NEAR(p[0], 0.5f * kChVol * 0.5f, 0.01f);  // Master
  EXPECT_EQ(p[2], 0.f);                              // insert 1 unused
  render(kRate);  // sample ends at 0.5 s
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);
  render(kRate / 10);
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);
  for (float v : p) {
    EXPECT_TRUE(std::isfinite(v));
    EXPECT_EQ(v, 0.f);
  }
}

TEST_F(MixerTest, RouteWhilePlayingNoDoubleProcessing) {
  const int a = dc(0.5f);
  musian_preview_channel(eng_, a);
  render(2400);
  const float full = 0.5f * kChVol;
  ASSERT_EQ(musian_route_channel(eng_, a, 5), 0);
  auto o = render(2400);
  for (int f = 0; f < 2400; ++f) EXPECT_NEAR(o[f * 2], full, 1e-5) << f;  // unity insert: no change
  float p[130];
  musian_mixer_peaks(eng_, p);
  ASSERT_EQ(musian_set_insert_volume(eng_, 6, 0.5f), 0);
  ASSERT_EQ(musian_route_channel(eng_, a, 6), 0);
  o = render(2400, 2400);
  for (int f = 0; f < 2400; ++f) {
    EXPECT_LE(o[f * 2], full + 1e-5f) << f;
    EXPECT_GE(o[f * 2], full * 0.5f - 1e-5f) << f;
    if (f > 0) EXPECT_LT(std::fabs(o[f * 2] - o[(f - 1) * 2]), 0.01f) << f;
  }
  EXPECT_NEAR(o[1000 * 2], full * 0.5f, 1e-5);
  musian_mixer_peaks(eng_, p);
  render(480);
  musian_mixer_peaks(eng_, p);
  EXPECT_EQ(p[10], 0.f);  // insert 5 no longer fed
  EXPECT_NEAR(p[12], full * 0.5f, 1e-5);
}

TEST_F(MixerTest, TrackRoutesToInsert) {
  ASSERT_EQ(musian_set_song_mode(eng_, 1), 0);
  const int t = musian_add_track(eng_);
  ASSERT_GT(t, 0);
  ASSERT_GT(musian_load_clip(eng_, t, wav(kRate, [](int64_t) { return 0.5f; }, [](int64_t) { return 0.5f; }).c_str(), 0), 0);
  ASSERT_EQ(musian_route_track(eng_, t, 7), 0);
  ASSERT_EQ(musian_set_insert_volume(eng_, 7, 0.f), 0);
  musian_play(eng_);
  auto o = render(4800);
  EXPECT_EQ(o[2000 * 2], 0.f);
  ASSERT_EQ(musian_set_insert_volume(eng_, 7, 1.f), 0);
  o = render(4800);
  EXPECT_NEAR(o[2000 * 2], 0.5f, 1e-5);
  float p[130];
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);
  EXPECT_NEAR(p[14], 0.5f, 1e-5);
  EXPECT_LT(musian_route_track(eng_, t + 50, 1), 0);
}

TEST_F(MixerTest, MasterLimiterHoldsCeiling) {
  const int a = dc(1.f), b = dc(1.f);  // 2 * 0.78 into Master
  ASSERT_EQ(musian_fx_set(eng_, 0, 0, 5), 0);  // limiter, ceiling -0.3 dB
  musian_preview_channel(eng_, a);
  musian_preview_channel(eng_, b);
  const auto o = render(kRate / 2);
  const float ceil = std::pow(10.f, -0.3f / 20.f);
  for (size_t i = 0; i < o.size(); ++i) ASSERT_LE(std::fabs(o[i]), ceil + 1e-6f) << i;
  EXPECT_GT(std::fabs(o[o.size() / 2]), 0.9f);
}

TEST_F(MixerTest, InsertDelayEchoFollowsBpm) {
  const int ch = channel(eng_, 64, [](int64_t i) { return i == 0 ? 1.f : 0.f; },
                         [](int64_t i) { return i == 0 ? 1.f : 0.f; });
  ASSERT_EQ(musian_route_channel(eng_, ch, 2), 0);
  ASSERT_EQ(musian_set_bpm(eng_, 120.0), 0);
  ASSERT_EQ(musian_fx_set(eng_, 2, 0, 2), 0);
  ASSERT_EQ(musian_fx_param(eng_, 2, 0, 2, 0.f), 0);  // ping-pong off
  ASSERT_EQ(musian_set_pattern_length(eng_, 64), 0);
  ASSERT_EQ(musian_set_step(eng_, ch, 0, 1), 0);
  musian_play(eng_);
  const auto o = render(kRate);
  size_t first = 0;
  while (first < o.size() / 2 && std::fabs(o[first * 2]) < 0.1f) ++first;
  ASSERT_LT(first, o.size() / 2);
  EXPECT_GT(std::fabs(o[(first + 18000) * 2]), 0.1f);
}

// ---- Sends, master link, sidechain (plan 09) ----

TEST_F(MixerTest, SendAddsPostFaderCopy) {
  const int a = dc(0.5f, 4 * kRate);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, 1.f, 0), 0);
  musian_preview_channel(eng_, a);
  float p[130];
  render(4800);
  musian_mixer_peaks(eng_, p);
  auto o = render(4800);
  ASSERT_EQ(musian_mixer_peaks(eng_, p), 0);
  EXPECT_NEAR(p[4], 0.5f * kChVol, 1e-5);  // insert 2 holds insert 1's signal once
  EXPECT_NEAR(o[4000 * 2], 2 * 0.5f * kChVol, 1e-5);  // Master gets it twice
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, 0.5f, 0), 0);
  o = render(4800);
  EXPECT_NEAR(o[4000 * 2 + 1], 1.5f * 0.5f * kChVol, 1e-5);
  ASSERT_EQ(musian_mixer_to_master(eng_, 2, 0), 0);
  o = render(4800);
  EXPECT_NEAR(o[4000 * 2], 0.5f * kChVol, 1e-5);
  ASSERT_EQ(musian_mixer_to_master(eng_, 1, 0), 0);
  o = render(4800);
  EXPECT_NEAR(o[4000 * 2], 0.f, 1e-6);  // no route left: silent
}

TEST_F(MixerTest, SendCyclesRefused) {
  EXPECT_EQ(musian_mixer_send(eng_, 1, 1, 1.f, 0), -1);
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, 1.f, 0), 0);
  EXPECT_EQ(musian_mixer_send(eng_, 2, 1, 1.f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 2, 1, 1.f, 1), -1);  // sidechain closes the loop too
  ASSERT_EQ(musian_mixer_send(eng_, 2, 3, 0.f, 1), 0);
  EXPECT_EQ(musian_mixer_send(eng_, 3, 1, 1.f, 0), -1);  // 1->2->(sc)3->1
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, -1.f, 0), 0);  // remove
  EXPECT_EQ(musian_mixer_send(eng_, 2, 1, 1.f, 0), 0);   // reverse now fine
  EXPECT_EQ(musian_mixer_send(eng_, 1, 2, 1.f, 0), -1);
}

TEST_F(MixerTest, SendBadArgs) {
  EXPECT_EQ(musian_mixer_send(nullptr, 1, 2, 1.f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 0, 2, 1.f, 0), -1);   // Master sends nowhere
  EXPECT_EQ(musian_mixer_send(eng_, 1, 0, 1.f, 0), -1);   // use to_master
  EXPECT_EQ(musian_mixer_send(eng_, 65, 2, 1.f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 1, 65, 1.f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, -1, 2, 1.f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 1, 2, 1.3f, 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 1, 2, std::nanf(""), 0), -1);
  EXPECT_EQ(musian_mixer_send(eng_, 1, 2, -1.f, 0), 0);  // removing nothing is fine
  EXPECT_EQ(musian_mixer_to_master(nullptr, 1, 0), -1);
  EXPECT_EQ(musian_mixer_to_master(eng_, 0, 0), -1);
  EXPECT_EQ(musian_mixer_to_master(eng_, 65, 0), -1);
  EXPECT_EQ(musian_mixer_to_master(eng_, 32, 1), 0);
}

TEST_F(MixerTest, DeepChainSumsWithoutLatency) {
  const Fn s = sine(997, 0.5);
  auto ref = [&](bool chain) {
    MusianEngine* e = musian_create(kRate);
    const int a = channel(e, kRate, s, s);
    musian_route_channel(e, a, 1);
    if (chain)
      for (int i = 1; i < 32; ++i) {
        EXPECT_EQ(musian_mixer_send(e, i, i + 1, 1.f, 0), 0);
        EXPECT_EQ(musian_mixer_to_master(e, i, 0), 0);
      }
    musian_preview_channel(e, a);
    auto o = render(e, 4800, 4096);
    musian_destroy(e);
    return o;
  };
  const auto direct = ref(false), chained = ref(true);
  for (int f = 2000; f < 4800; ++f) ASSERT_NEAR(chained[f * 2], direct[f * 2], 1e-5) << f;
}

TEST_F(MixerTest, SendToggleIsRamped) {
  const int a = dc(0.5f, 4 * kRate);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  musian_preview_channel(eng_, a);
  std::vector<float> all = render(4800);
  auto step = [&](int r) {
    ASSERT_EQ(r, 0);
    const auto o = render(4800);
    all.insert(all.end(), o.begin(), o.end());
  };
  step(musian_mixer_send(eng_, 1, 2, 1.f, 0));
  step(musian_mixer_to_master(eng_, 1, 0));
  step(musian_mixer_send(eng_, 1, 2, -1.f, 0));  // last route removed
  step(musian_mixer_to_master(eng_, 1, 1));
  float maxD = 0;
  for (size_t f = 2400; f + 1 < all.size() / 2; ++f)
    maxD = std::max(maxD, std::fabs(all[(f + 1) * 2] - all[f * 2]));
  EXPECT_LT(maxD, 0.005f);
  EXPECT_NEAR(all[(3 * 4800 + 4000) * 2], 0.f, 1e-6);
}

TEST_F(MixerTest, SidechainLinkCarriesNoAudio) {
  const int a = dc(0.5f, 4 * kRate);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, 1.f, 1), 0);
  musian_preview_channel(eng_, a);
  float p[130];
  render(4800);
  musian_mixer_peaks(eng_, p);
  const auto o = render(4800);
  musian_mixer_peaks(eng_, p);
  EXPECT_EQ(p[4], 0.f);
  EXPECT_NEAR(o[4000 * 2], 0.5f * kChVol, 1e-5);
}

TEST_F(MixerTest, SoloedInsertHeardThroughItsSend) {
  const int a = dc(0.5f, 4 * kRate);
  const int b = dc(0.25f, 4 * kRate);
  ASSERT_EQ(musian_route_channel(eng_, a, 1), 0);
  ASSERT_EQ(musian_route_channel(eng_, b, 3), 0);
  ASSERT_EQ(musian_mixer_send(eng_, 1, 2, 1.f, 0), 0);
  ASSERT_EQ(musian_mixer_to_master(eng_, 1, 0), 0);  // 1 only via bus 2
  ASSERT_EQ(musian_set_insert_solo(eng_, 1, 1), 0);
  musian_preview_channel(eng_, a);
  musian_preview_channel(eng_, b);
  const auto o = render(4800);
  EXPECT_NEAR(o[4000 * 2], 0.5f * kChVol, 1e-5);  // 3 silenced, 1 heard through 2
}
