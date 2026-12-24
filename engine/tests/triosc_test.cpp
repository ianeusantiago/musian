// Plan 24: the Tri Osc instrument.
#include <array>
#include <cstdio>

#include "instrument_test_util.h"

using namespace insttest;

namespace {
constexpr int kType = 3;
enum O { kWave, kVol, kPan, kCoarse, kFine, kPhase, kDetune, kStereoPhase, kInvert, kStride };
enum G { kRandom = 3 * kStride, kAm, kCount };
enum W { kSine, kTri, kSquare, kSaw, kRounded, kNoise, kWaves };
constexpr float kGain = 0.5f;  // of one oscillator at volume 1

float wave(int w) { return static_cast<float>(w) / (kWaves - 1); }
float coarse(int semis) { return static_cast<float>(semis + 24) / 48.f; }
float cents(double c) { return static_cast<float>((c + 100) / 200); }
float longT(double sec) { return static_cast<float>(std::cbrt(sec / 10.0)); }
float shortT(double sec) { return static_cast<float>(std::cbrt(sec / 2.0)); }

class TriOsc : public InstrumentTest {
 protected:
  // Oscillator 1 alone, unity channel gain.
  int plain(int w) {
    const int ch = instrument(kType);
    osc(ch, 0, kWave, wave(w));
    osc(ch, 0, kVol, 1.f);
    osc(ch, 1, kVol, 0.f);
    osc(ch, 2, kVol, 0.f);
    EXPECT_EQ(musian_set_channel_volume(eng_, ch, 1.f), 0);
    return ch;
  }
  void osc(int ch, int o, int p, float v) { param(ch, o * kStride + p, v); }
  void ins(int ch, int t, int p, float v) { EXPECT_EQ(musian_channel_ins_param(eng_, ch, t, p, v), 0); }
  std::vector<float> preview(int ch, int pitch, int64_t frames = 20000) {
    musian_stop(eng_);
    render(2000);
    EXPECT_EQ(musian_preview_note(eng_, ch, pitch, 1.f), 0);
    return render(frames);
  }
};
}  // namespace

TEST_F(TriOsc, ApiAndDefaults) {
  ASSERT_EQ(musian_instrument_param_count(kType), kCount);
  const int ch = instrument(kType);
  EXPECT_EQ(musian_instrument_type(eng_, ch), kType);
  for (int p = 0; p < kCount; ++p) EXPECT_EQ(musian_instrument_get(eng_, ch, p), musian_instrument_param_default(kType, p));
  for (int o = 0; o < 3; ++o) {  // neutral pitch, phase and stereo
    for (int p : {kPan, kCoarse, kFine, kDetune}) EXPECT_EQ(musian_instrument_get(eng_, ch, o * kStride + p), 0.5f);
    for (int p : {kPhase, kStereoPhase, kInvert}) EXPECT_EQ(musian_instrument_get(eng_, ch, o * kStride + p), 0.f);
  }
  // The INS and Misc tabs apply, Mod X / Mod Y included.
  EXPECT_EQ(musian_channel_misc_param(eng_, ch, 2, 0.5f), 0);
  EXPECT_EQ(musian_channel_misc_get(eng_, ch, 2), 0.5f);
  for (int kind : {8, 9, 12, 13}) EXPECT_GT(musian_automation_create(eng_, kind, ch, 0, 0), 0) << kind;
  EXPECT_GT(musian_automation_create(eng_, 20, ch, kAm, 0), 0);
  EXPECT_GT(peak(preview(ch, 60)), 0.1f);
}

TEST_F(TriOsc, PhaseIsExactAtNoteStart) {
  struct Case {
    int w;
    double deg;
    float want;
  };
  for (const Case c : {Case{kSine, 0, 0}, Case{kSine, 90, 1}, Case{kSine, 210, -0.5f}, Case{kTri, 0, 0}, Case{kTri, 45, 0.5f},
                       Case{kTri, 270, -1}, Case{kSquare, 90, 1}, Case{kSquare, 270, -1}, Case{kSaw, 90, -0.5f},
                       Case{kSaw, 180, 0}, Case{kSaw, 270, 0.5f}, Case{kRounded, 180, 0}}) {
    const int ch = plain(c.w);
    osc(ch, 0, kPhase, static_cast<float>(c.deg / 360));
    osc(ch, 0, kStereoPhase, 0.5f);  // right: half a cycle later
    const auto out = preview(ch, 33, 64);  // 55 Hz
    EXPECT_NEAR(out[0], c.want * kGain, 0.006) << c.w << " at " << c.deg;
    EXPECT_NEAR(out[1], -c.want * kGain, 0.006) << c.w << " at " << c.deg;
    musian_remove_channel(eng_, ch);
  }
}

TEST_F(TriOsc, HighNotesDoNotAlias) {
  for (int w : {kTri, kSquare, kSaw, kRounded})
    for (int pitch : {120, 113, 97, 84}) {  // C9 = 8372 Hz
      const int ch = plain(w);
      const auto out = preview(ch, pitch);
      EXPECT_GT(rms(out, 2000, 10192), 0.1);
      EXPECT_LT(aliasDb(out, 2000, 8192, 440 * std::exp2((pitch - 69) / 12.0)), -60.0) << w << " at " << pitch;
      musian_remove_channel(eng_, ch);
    }
}

TEST_F(TriOsc, PitchDetunePanInvert) {
  const int ch = plain(kSine);
  osc(ch, 0, kCoarse, coarse(12));
  osc(ch, 0, kFine, cents(50));
  auto out = preview(ch, 57);
  EXPECT_NEAR(freq(out, 0, 20000), 440 * std::exp2(0.5 / 12), 0.2);
  osc(ch, 0, kCoarse, coarse(0));
  osc(ch, 0, kFine, cents(0));
  osc(ch, 0, kDetune, 1.f);  // +100 cents between the sides
  out = preview(ch, 69);
  EXPECT_NEAR(freq(out, 0, 20000, 0), 440 * std::exp2(-0.5 / 12), 0.2);
  EXPECT_NEAR(freq(out, 0, 20000, 1), 440 * std::exp2(0.5 / 12), 0.2);
  osc(ch, 0, kDetune, 0.5f);
  osc(ch, 0, kPan, 0.f);
  out = preview(ch, 69);
  EXPECT_NEAR(rms(out, 0, 20000, 0), kGain, 0.01);  // equal power: 1/sqrt 2 x sqrt 2
  EXPECT_LT(rms(out, 0, 20000, 1), 1e-4);
  osc(ch, 0, kPan, 0.5f);
  osc(ch, 1, kVol, 1.f);  // the same wave inverted cancels
  osc(ch, 1, kWave, wave(kSine));
  osc(ch, 1, kCoarse, 0.5f);
  osc(ch, 1, kInvert, 1.f);
  EXPECT_LT(peak(preview(ch, 69)), 1e-6f);
}

TEST_F(TriOsc, Osc3ModulatesTheOthers) {
  const int ch = plain(kSine);
  osc(ch, 2, kWave, wave(kSine));
  osc(ch, 2, kCoarse, coarse(-12));
  osc(ch, 2, kVol, 1.f);
  param(ch, kAm, 1.f);
  const auto out = preview(ch, 69, 4000);
  for (int64_t f = 0; f < 4000; f += 7) {
    const double t = 2 * kPi * static_cast<double>(f) / kRate;
    ASSERT_NEAR(out[static_cast<size_t>(f * 2)], kGain * std::sin(440 * t) * std::sin(220 * t), 2e-3) << f;
  }
  osc(ch, 2, kVol, 0.f);  // depth 0: oscillator 1 alone
  EXPECT_NEAR(peak(preview(ch, 69, 4000)), kGain, 1e-3);
  // Saw x saw at C9: every product stays below Nyquist.
  osc(ch, 2, kVol, 1.f);
  osc(ch, 0, kWave, wave(kSaw));
  osc(ch, 2, kWave, wave(kSaw));
  osc(ch, 2, kCoarse, coarse(0));
  EXPECT_LT(aliasDb(preview(ch, 108), 2000, 8192, 4186.009), -60.0);
}

TEST_F(TriOsc, InsVolumeEnvelopeMatchesTheSampler) {
  // A 90 degree 0-ish Hz sine is DC: the envelope alone shows, as on a DC sample.
  const int smp = musian_add_channel(eng_, wav(96000, [](int64_t) { return 0.5f; }, "dc.wav").c_str());
  const int ch = plain(kSine);
  osc(ch, 0, kPhase, 0.25f);
  osc(ch, 0, kCoarse, coarse(-24));
  for (int c : {smp, ch}) {
    ins(c, 1, 0, 1);
    ins(c, 1, 1, shortT(0.01));
    ins(c, 1, 2, longT(0.02));
    ins(c, 1, 3, shortT(0.01));
    ins(c, 1, 4, longT(0.03));
    ins(c, 1, 5, 0.5f);
    ins(c, 1, 6, longT(0.05));
    ins(c, 1, 7, 0.5f);
    ins(c, 1, 9, -0.5f);
  }
  EXPECT_EQ(musian_set_channel_volume(eng_, smp, 1.f), 0);
  std::vector<float> out[2];
  for (int i = 0; i < 2; ++i) {
    musian_set_channel_mute(eng_, i ? smp : ch, 1);
    musian_set_channel_mute(eng_, i ? ch : smp, 0);
    MusianNoteEx n = note(0, 48, i ? 12 : 72);  // 12 - 24 semitones: 4 Hz
    n.release = 0.7f;
    ASSERT_EQ(notes(i ? ch : smp, {n}), 0);
    musian_stop(eng_);
    render(4800);
    musian_seek(eng_, 0);
    musian_play(eng_);
    out[i] = render(24000);
  }
  double worst = 0;
  for (int64_t f = 0; f < 24000; ++f) {
    const double carrier = std::cos(2 * kPi * 440 * std::exp2((-12 - 69) / 12.0) * static_cast<double>(f) / kRate);
    worst = std::max(worst, std::fabs(out[1][static_cast<size_t>(f * 2)] - out[0][static_cast<size_t>(f * 2)] * carrier));
  }
  EXPECT_GT(peak(out[0]), 0.4f);
  EXPECT_LT(worst, 1e-3);
}

TEST_F(TriOsc, InsPitchFilterAndTracking) {
  const int ch = plain(kSaw);
  ins(ch, 4, 0, 1);
  ins(ch, 4, 10, 1.f);  // pitch envelope at sustain: +12 semitones
  EXPECT_NEAR(freq(preview(ch, 57), 2000, 20000), 440, 1);
  EXPECT_LT(aliasDb(preview(ch, 108), 4000, 8192, 8372.018), -60.0);  // follows the pitch, no alias
  ins(ch, 4, 0, 0);
  const double open = rms(preview(ch, 69), 4000, 20000);
  ins(ch, 5, 0, 0.2f);  // Mod X: 80 Hz
  ins(ch, 5, 2, 1);
  const double closed = rms(preview(ch, 69), 4000, 20000);
  EXPECT_LT(closed, open * 0.1);
  EXPECT_EQ(musian_channel_misc_param(eng_, ch, 2, 0.8f), 0);  // Mod X level opens it again
  EXPECT_GT(rms(preview(ch, 69), 4000, 20000), open * 0.9);
}

TEST_F(TriOsc, NoteOffPolyphonyAndStealing) {
  const int ch = plain(kSine);
  ASSERT_EQ(notes(ch, {note(0, 24, 69)}), 0);
  musian_play(eng_);
  auto out = render(12000);
  EXPECT_GT(peak(out, 5900, 6000), 0.4f);
  EXPECT_LT(maxStep(out, 0, 12000), 0.04f);
  EXPECT_EQ(peak(out, 6000 + 481, 12000), 0.f);  // released over 10 ms
  // 17 low notes: the first one is stolen, faded, never cut.
  std::vector<MusianNoteEx> ns;
  for (int i = 0; i < 17; ++i) ns.push_back(note(i, 300, static_cast<uint8_t>(20 + i), 0.1f));
  ASSERT_EQ(notes(ch, ns), 0);
  musian_stop(eng_);
  render(4800);
  musian_seek(eng_, 0);
  musian_play(eng_);
  out = render(48000);
  EXPECT_LT(maxStep(out, 0, 48000), 0.02f);
}

TEST_F(TriOsc, SlideAndPorta) {
  const int ch = plain(kSine);
  ASSERT_EQ(notes(ch, {note(0, 80, 69), slideNote(24, 12, 81), portaNote(96, 80, 69)}), 0);
  ASSERT_EQ(musian_channel_sampler_param(eng_, ch, 13, 100), 0);
  musian_play(eng_);
  const auto out = render(48000);
  EXPECT_NEAR(freq(out, 0, 6000), 440, 1);
  EXPECT_NEAR(freq(out, 9100, 19900), 880, 1);
  EXPECT_GT(freq(out, 24000, 25200), 700);
  EXPECT_NEAR(freq(out, 28900, 43000), 440, 1);
}

TEST_F(TriOsc, VolumeEnvelopeSwitchedOffInTheReleaseEndsTheVoice) {
  const int ch = plain(kSaw);
  ins(ch, 1, 0, 1);
  ins(ch, 1, 5, 1.f);
  ins(ch, 1, 6, longT(0.6));
  ASSERT_EQ(notes(ch, {note(0, 24, 60)}), 0);
  musian_play(eng_);
  const auto before = render(kRate / 2);  // the note is 0.125 s long: well into the release
  const float level = peak(before, kRate / 2 - 480);
  ASSERT_GT(level, 0.01f);
  ASSERT_LT(level, 0.3f);
  ins(ch, 1, 0, 0);
  const auto out = render(kRate / 2);
  EXPECT_LT(peak(out, 0, 480), level * 1.1f);  // no jump back to full level
  EXPECT_EQ(peak(out, 1200), 0.f);
  // Switched off while the note is held: it plays on at full level, then ends.
  ins(ch, 1, 0, 1);
  musian_stop(eng_);
  render(kRate);
  ASSERT_EQ(notes(ch, {note(0, 96, 60)}), 0);
  musian_play(eng_);
  render(9600);
  ins(ch, 1, 0, 0);
  const auto held = render(kRate / 2);
  EXPECT_GT(peak(held, 4800, 9600), 0.5f);
  EXPECT_EQ(peak(held, 24000 - 9600 + 600), 0.f);
}

TEST_F(TriOsc, LowNotesKeepTheirTop) {
  const int ch = plain(kSaw);
  ASSERT_EQ(notes(ch, {note(0, 384, 21)}), 0);
  musian_play(eng_);
  const auto out = render(60000);  // A0, 27.5 Hz: 16 to 19 kHz is above partial 512
  double want = 0;
  for (int k = 582; k <= 690; ++k) want += 0.5 * std::pow(2 / (kPi * k), 2);
  double got = 0;
  const int n = 48000;
  for (int k = 582; k <= 690; ++k) {
    const double w = 2 * kPi * 27.5 * k / kRate;
    double re = 0, im = 0;
    for (int i = 0; i < n; ++i) {
      re += out[static_cast<size_t>((i + 2000) * 2)] * std::cos(w * i);
      im += out[static_cast<size_t>((i + 2000) * 2)] * std::sin(w * i);
    }
    got += 2 * (re * re + im * im) / n / n;
  }
  EXPECT_NEAR(10 * std::log10(got / (want * kGain * kGain) + 1e-30), 0, 1.5);
  EXPECT_LT(aliasDb(out, 2000, 32768, 27.5), -60.0);
}

TEST_F(TriOsc, PhaseRandomness) {
  const int ch = plain(kSine);
  osc(ch, 0, kPhase, 0.1f);
  EXPECT_EQ(preview(ch, 60, 100), preview(ch, 60, 100));
  param(ch, kRandom, 1.f);
  EXPECT_NE(preview(ch, 60, 100), preview(ch, 60, 100));
  // The same from every Play, whatever was previewed before.
  ASSERT_EQ(notes(ch, {note(0, 24, 69), note(48, 24, 69)}), 0);
  std::vector<float> runs[2];
  for (auto& r : runs) {
    preview(ch, 50, 3000);
    musian_stop(eng_);
    render(4800);
    musian_seek(eng_, 0);
    musian_play(eng_);
    r = render(20000);
  }
  EXPECT_EQ(runs[0], runs[1]);
}

TEST_F(TriOsc, DeterministicWithEverything) {
  expectDeterministic([this] {
    const int a = instrument(kType), b = instrument(kType);
    for (int o = 0; o < 3; ++o) {
      osc(a, o, kWave, wave(kTri + o));
      osc(a, o, kVol, 0.6f);
      osc(a, o, kDetune, 0.6f);
      osc(a, o, kStereoPhase, 0.2f);
    }
    osc(b, 1, kWave, wave(kNoise));
    osc(b, 1, kVol, 0.2f);
    param(a, kRandom, 0.8f);
    param(b, kAm, 1.f);
    for (int t = 0; t < 5; ++t) {
      if (t > 0) {
        ins(a, t, 0, 1);
        ins(a, t, 2, 0.15f);
        ins(a, t, 4, 0.25f);
        ins(a, t, 5, 0.6f);
        ins(a, t, 6, 0.2f);
        ins(a, t, 10, 0.3f);
      }
      ins(a, t, 20, 0.2f);
      ins(a, t, 25, t == 2 ? 1.f : 0.f);
      ins(a, t, 26, t % 2 ? 1.f : 0.f);  // global LFOs
    }
    ins(a, 5, 0, 0.6f);
    ins(a, 5, 1, 0.4f);
    ins(a, 5, 2, 5);
    busyPattern(a, b);
  });
}

// The wave can change between two control ticks of a sounding voice.
TEST_F(TriOsc, WaveChangesFromNoiseWhileANoteSounds) {
  const int ch = plain(kSine);
  for (int other : {kSine, kTri, kSquare, kSaw}) {
    osc(ch, 0, kWave, wave(5));  // noise
    musian_preview_note(eng_, ch, 60, 1.f);
    EXPECT_GT(peak(render(101)), 0.1f);
    osc(ch, 0, kWave, wave(other));
    const auto out = render(4800);
    EXPECT_TRUE(finite(out));
    EXPECT_NEAR(freq(out, 100, 4800), 261.63, 1.0) << other;
    musian_stop(eng_);
    render(960);
  }
}

TEST_F(TriOsc, ExportTailWaitsForADelayedNote) {
  const int ch = plain(kSine);
  ins(ch, 1, 0, 1);
  ins(ch, 1, 1, shortT(1.0));  // 1 s of envelope delay
  ins(ch, 1, 6, longT(0.05));
  ASSERT_EQ(musian_pattern_set_length(eng_, 1, 1), 0);
  ASSERT_EQ(notes(ch, {note(0, 288, 69)}), 0);  // 1.5 s from the only step
  const wavtest::Wav w = exportWav(1, false);
  ASSERT_TRUE(w.ok);
  EXPECT_GT(w.frames(), 72000u);
  EXPECT_GT(peak(w.floats, 50000, 70000), 0.4f);
}

TEST_F(TriOsc, Perf) {
  const int ch = plain(kSaw);
  for (int o = 0; o < 3; ++o) {
    osc(ch, o, kWave, wave(kSaw));
    osc(ch, o, kVol, 0.5f);
    osc(ch, o, kDetune, 0.7f);
  }
  std::vector<MusianNoteEx> ns;
  for (int i = 0; i < 16; ++i) ns.push_back(note(0, 1536, static_cast<uint8_t>(40 + i * 3)));
  ASSERT_EQ(notes(ch, ns), 0);
  for (int filter = 0; filter < 2; ++filter) {
    if (filter) {
      ins(ch, 5, 0, 0.6f);
      ins(ch, 1, 0, 1);
      ins(ch, 4, 20, 0.1f);
    }
    musian_seek(eng_, 0);
    musian_play(eng_);
    render(512);
    const auto t0 = std::chrono::steady_clock::now();
    const auto out = render(512 * 50, {512});
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 50;
    std::printf("[ bench ] tri osc, 16 voices%s, 512 frames (whole engine): %.3f ms/block\n",
                filter ? " + INS filter, envelope, pitch LFO" : "", ms);
    EXPECT_GT(peak(out), 0.1f);
    EXPECT_LT(ms, 15.0);
  }
}
