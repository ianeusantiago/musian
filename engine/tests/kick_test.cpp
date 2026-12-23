// Plan 24: the Musian Kick instrument.
#include <cstdio>

#include "instrument_test_util.h"

using namespace insttest;

namespace {
constexpr int kType = 2;
enum P { kMax, kMin, kFreqDecay, kDecay, kHold, kClick, kClickTone, kDrive, kOutput, kKeyTrack, kVelSens, kCount };

constexpr float kLevel = 0.88f;  // of a full kick at unity gain

float maxFreq(double hz) { return static_cast<float>(std::log(hz / 100.0) / std::log(40.0)); }
float minFreq(double hz) { return static_cast<float>(std::log10(hz / 20.0)); }
float cubic(double sec, double max) { return static_cast<float>(std::cbrt(sec / max)); }

class Kick : public InstrumentTest {
 protected:
  // No click, no distortion, unity output and channel gain, constant pitch.
  int plain(double hz = 100.0, double decay = 4.0, double hold = 0.5) {
    const int ch = instrument(kType);
    param(ch, kMax, maxFreq(std::max(100.0, hz)));
    param(ch, kMin, minFreq(std::min(200.0, hz)));
    param(ch, kFreqDecay, 0.f);
    param(ch, kDecay, cubic(decay, 4.0));
    param(ch, kHold, cubic(hold, 0.5));
    param(ch, kClick, 0.f);
    param(ch, kDrive, 0.f);
    EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.f / kLevel), 0);
    return ch;
  }
};
}  // namespace

TEST_F(Kick, ApiAndDefaults) {
  EXPECT_EQ(musian_instrument_param_count(kType), kCount);
  EXPECT_EQ(musian_instrument_param_count(99), -1);
  EXPECT_EQ(musian_add_instrument_channel(eng_, 0), -1);
  EXPECT_EQ(musian_add_instrument_channel(eng_, 99), -1);
  const int ch = instrument(kType);
  EXPECT_EQ(musian_instrument_type(eng_, ch), kType);
  EXPECT_EQ(musian_instrument_type(eng_, 999), -100);
  for (int p = 0; p < kCount; ++p) {
    EXPECT_EQ(musian_instrument_get(eng_, ch, p), musian_instrument_param_default(kType, p)) << p;
    param(ch, p, 0.25f);
    EXPECT_EQ(musian_instrument_get(eng_, ch, p), 0.25f);
  }
  EXPECT_EQ(musian_instrument_param(eng_, ch, kCount, 0.5f), -1);
  EXPECT_EQ(musian_instrument_param(eng_, ch, -1, 0.5f), -1);
  EXPECT_EQ(musian_instrument_param(eng_, ch, 0, 1.01f), -1);
  EXPECT_EQ(musian_instrument_param(eng_, ch, 0, std::nanf("")), -1);
  EXPECT_EQ(musian_instrument_param(eng_, 999, 0, 0.5f), -100);
  EXPECT_TRUE(std::isnan(musian_instrument_get(eng_, ch, kCount)));
  EXPECT_TRUE(std::isnan(musian_instrument_param_default(kType, kCount)));
  EXPECT_EQ(musian_synth_param(eng_, ch, 0, 0.5f), -1);  // the synth API stays the synth's
  const int sy = musian_add_instrument_channel(eng_, 1);
  EXPECT_EQ(musian_instrument_type(eng_, sy), 1);
  EXPECT_EQ(musian_synth_param(eng_, sy, 0, 0.5f), 0);
  EXPECT_EQ(musian_instrument_get(eng_, sy, 0), 0.5f);
}

TEST_F(Kick, SweepsFromMaxToMin) {
  const int ch = plain(50.0);
  param(ch, kMax, maxFreq(2000));
  param(ch, kFreqDecay, cubic(0.5, 2.0));
  EXPECT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(kRate * 2);
  // f(t) = min + (max - min) e^(-5 t / T): mean over the window.
  const auto mean = [](double a, double b) { return 50 + 1950 * 0.1 / (b - a) * (std::exp(-a / 0.1) - std::exp(-b / 0.1)); };
  EXPECT_NEAR(freq(out, 0, 960), mean(0, 0.02), 60);
  EXPECT_NEAR(freq(out, 4800, 9600), mean(0.1, 0.2), 15);
  EXPECT_NEAR(freq(out, 48000, 96000), 50, 0.5);
  EXPECT_NEAR(out[0], 0.f, 0.05f);  // phase reset (band-limited onset), no pre-delay:
  EXPECT_NEAR(out[2 * 6], std::sin(2 * kPi * 2000 * 6 / kRate), 0.05);  // on time to the sample
}

TEST_F(Kick, HoldThenDecayTime) {
  const int ch = plain(200.0, 0.5, 0.25);
  EXPECT_EQ(musian_preview_note(eng_, ch, 72, 1.f), 0);
  const auto out = render(kRate * 2);
  EXPECT_NEAR(peak(out, 0, 12000), 1.f, 0.03f);  // the 5 Hz DC filter settles
  EXPECT_NEAR(peak(out, 11500, 12000), 1.f, 0.01f);
  // -60 dB after hold + decay.
  EXPECT_NEAR(20 * std::log10(peak(out, 12000 + 24000, 12000 + 24240)), -60.0, 0.7);
  EXPECT_EQ(peak(out, 90000, 96000), 0.f);  // ends, DC filter included
}

TEST_F(Kick, KeyTrackingAndVelocity) {
  const int ch = plain(100.0);
  EXPECT_EQ(musian_preview_note(eng_, ch, 84, 0.5f), 0);
  auto out = render(kRate / 2);
  EXPECT_NEAR(freq(out, 0, kRate / 2), 100, 0.5);  // off: the key does not matter
  const float full = musian_instrument_param_default(kType, kVelSens);
  EXPECT_NEAR(peak(out), 1.f - full * 0.5f, 0.03f);
  param(ch, kKeyTrack, 1.f);
  param(ch, kVelSens, 0.f);
  musian_preview_note(eng_, ch, 84, 0.5f);
  out = render(kRate / 2);
  EXPECT_NEAR(freq(out, 4800, kRate / 2), 200, 1);
  EXPECT_NEAR(peak(out, 4800), 1.f, 0.01f);
  musian_preview_note(eng_, ch, 72, 1.f);  // C5 = as set
  out = render(kRate / 2);
  EXPECT_NEAR(freq(out, 4800, kRate / 2), 100, 0.5);
}

TEST_F(Kick, FastRollsStayCleanAndBounded) {
  for (const double hz : {20.0, 55.0}) {
    reopen(200.0);
    const int ch = plain(hz, 4.0, 0.0);
    param(ch, kMax, maxFreq(100));
    param(ch, kFreqDecay, cubic(0.05, 2.0));
    for (int i = 0; i < 16; ++i) {
      const MusianStepEx s = step(72, 1.f, 4);  // 1/64 at 200 BPM: 18.75 ms apart
      ASSERT_EQ(musian_set_step_ex(eng_, ch, i, &s), 0);
    }
    musian_play(eng_);
    const auto out = render(kRate * 3);
    ASSERT_TRUE(finite(out));
    // A 100 Hz sine moves 0.013 a frame; the 2 ms crossfade adds up to 0.021.
    EXPECT_LT(maxStep(out, 1, kRate * 3), 0.04f) << hz;
    EXPECT_LT(peak(out), 1.6f) << hz;
    double dc = 0;
    for (int64_t f = kRate; f < kRate * 3; ++f) dc += out[static_cast<size_t>(f * 2)];
    EXPECT_LT(std::fabs(dc / (kRate * 2)), 0.01) << hz;
  }
}

TEST_F(Kick, FullDistortionDoesNotAlias) {
  const int ch = plain(200.0);
  param(ch, kDrive, 1.f);
  param(ch, kKeyTrack, 1.f);
  musian_preview_note(eng_, ch, 72 + 36, 1.f);  // 1600 Hz constant
  const auto out = render(kRate / 2);
  EXPECT_LT(aliasDb(out, 4800, 8192, 1600), -60.0);
  EXPECT_LT(peak(out), 1.3f);
  EXPECT_GT(rms(out, 4800, 12800), 0.85);  // close to a square
}

TEST_F(Kick, ClickLevelAndTone) {
  const int ch = plain(20.0, 0.001);
  param(ch, kHold, 0.f);
  param(ch, kClick, 1.f);
  double hf[2];
  for (int i = 0; i < 2; ++i) {
    param(ch, kClickTone, static_cast<float>(i));
    render(4800);
    musian_preview_note(eng_, ch, 72, 1.f);
    const auto out = render(4800);
    EXPECT_GT(peak(out), 0.2f);
    EXPECT_LE(peak(out), 1.6f);
    double d = 0;
    for (int64_t f = 1; f < 480; ++f) d += std::pow(out[static_cast<size_t>(f * 2)] - out[static_cast<size_t>(f * 2 - 2)], 2);
    hf[i] = d / std::pow(rms(out, 0, 480), 2);
  }
  EXPECT_GT(hf[1], hf[0] * 4);
}

TEST_F(Kick, DefaultStaysUnderFullScale) {
  const int ch = instrument(kType);
  EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.f), 0);
  musian_preview_note(eng_, ch, 72, 1.f);
  const auto out = render(kRate);
  EXPECT_LE(peak(out), 1.f);
  EXPECT_GT(peak(out), 0.85f);
}

TEST_F(Kick, ClickIsAsLoudAtEveryRate) {
  double db[2];
  for (int i = 0; i < 2; ++i) {
    const int rate = i ? 96000 : 48000;
    MusianEngine* e = musian_create(rate);
    const int ch = musian_add_instrument_channel(e, kType);
    musian_instrument_param(e, ch, kClick, 1.f);
    musian_instrument_param(e, ch, kClickTone, 1.f);
    musian_preview_note(e, ch, 72, 1.f);
    std::vector<float> out(static_cast<size_t>(rate));
    musian_render_offline(e, out.data(), rate / 2);
    db[i] = bandDb(out, rate, 0.02, 4000, 14000);
    musian_destroy(e);
  }
  EXPECT_NEAR(db[1], db[0], 1.0);
}

TEST_F(Kick, SlidePortaFinePitchAndPitchKnob) {
  const int ch = plain(100.0);
  param(ch, kKeyTrack, 1.f);
  std::vector<MusianNoteEx> ns = {note(0, 24, 72), slideNote(12, 6, 84), portaNote(96, 24, 72)};
  ns[2].fine_pitch = 1.f;
  ASSERT_EQ(notes(ch, ns), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 13, 100), 0);  // slide time of porta notes
  musian_play(eng_);
  const auto out = render(48000);
  EXPECT_NEAR(freq(out, 0, 2900), 100, 3);
  EXPECT_NEAR(freq(out, 6000, 20000), 200, 2);
  EXPECT_NEAR(freq(out, 24000 + 6000, 47000), 100 * std::exp2(1 / 12.0), 1);
  EXPECT_GT(freq(out, 24000, 24000 + 1400), 150);  // still gliding down from the slide's pitch
  musian_stop(eng_);
  render(4800);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 9, 200), 0);
  musian_preview_note(eng_, ch, 72, 1.f);
  EXPECT_NEAR(freq(render(24000), 2400, 24000), 100 * std::exp2(2 / 12.0), 1);
}

TEST_F(Kick, StopAndRemovalFadeWithoutClicks) {
  const int ch = plain(100.0);
  for (int i = 0; i < 2; ++i) {
    musian_preview_note(eng_, ch, 72, 1.f);
    render(6000);
    if (i == 0) musian_stop(eng_);
    else musian_remove_channel(eng_, ch);
    const auto out = render(48000);
    EXPECT_GT(peak(out, 0, 100), 0.05f);
    EXPECT_LT(maxStep(out, 0, 48000), 0.03f);
    EXPECT_LT(peak(out, 24000, 48000), 1e-3f);
  }
}

TEST_F(Kick, RemovalKeepsTheLevelItHad) {
  // Muted: stays silent. Turned down by its Misc level: fades from there.
  for (int i = 0; i < 2; ++i) {
    const int ch = plain(100.0);
    if (i == 0) ASSERT_EQ(musian_set_channel_mute(eng_, ch, 1), 0);
    else ASSERT_EQ(musian_channel_misc_param(eng_, ch, 1, 0.2f), 0);
    musian_preview_note(eng_, ch, 72, 1.f);
    const auto before = render(6000);
    musian_remove_channel(eng_, ch);
    EXPECT_LE(peak(render(2000)), peak(before) * 1.01f) << i;
    render(24000);
  }
}

TEST_F(Kick, DeterministicWithEverything) {
  expectDeterministic([this] {
    const int a = instrument(kType), b = instrument(kType);
    param(a, kKeyTrack, 1.f);
    param(b, kDrive, 0.7f);
    param(b, kDecay, 0.8f);
    busyPattern(a, b);
  });
}

TEST_F(Kick, AutomationKind20) {
  const int ch = plain(200.0);
  EXPECT_EQ(musian_automation_create(eng_, 20, ch, kCount, 0), -1);
  EXPECT_EQ(musian_automation_create(eng_, 6, ch, 0, 0), -1);
  EXPECT_EQ(musian_automation_create(eng_, 20, musian_add_synth_channel(eng_), 0, 0), -1);
  const int id = musian_automation_create(eng_, 20, ch, kOutput, 0);
  ASSERT_GT(id, 0);
  const float t[] = {0, 192}, v[] = {0.8f, 0.f};
  ASSERT_EQ(musian_automation_set_points(eng_, id, t, v, nullptr, nullptr, 2), 0);
  const int track = musian_add_track(eng_);
  ASSERT_GT(musian_add_automation_clip(eng_, track, id, 0, 96000, 0), 0);
  ASSERT_GT(musian_add_pattern_clip(eng_, track, 1, 0, 96000, 0), 0);
  ASSERT_EQ(notes(ch, {note(0, 24, 72)}), 0);
  musian_set_song_mode(eng_, 1);
  musian_play(eng_);
  const auto out = render(48000);
  EXPECT_NEAR(peak(out, 0, 400), 1.f, 0.03f);
  EXPECT_NEAR(peak(out, 23900, 24140), 0.5f, 0.05f);
  EXPECT_NEAR(musian_instrument_get(eng_, ch, kOutput), 0.f, 0.01f);
}

TEST_F(Kick, Perf) {
  const int ch = plain(50.0);
  param(ch, kDrive, 1.f);
  musian_preview_note(eng_, ch, 72, 1.f);
  render(512);
  const auto t0 = std::chrono::steady_clock::now();
  const auto out = render(512 * 50, {512});
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 50;
  std::printf("[ bench ] kick, 512 frames (whole engine): %.3f ms/block\n", ms);
  EXPECT_GT(peak(out), 0.1f);
  EXPECT_LT(ms, 10.0);
}
