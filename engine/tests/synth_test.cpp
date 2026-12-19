#include <gtest/gtest.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <vector>

#include "synth/envelope.h"
#include "synth/lfo.h"
#include "synth/oscillator.h"
#include "synth/svf.h"
#include "synth/synth_engine.h"
#include "synth/synth_params.h"

using namespace musian;
using namespace musian::synth;

namespace {

constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;
constexpr double kFpb120 = kRate * 60.0 / 120.0;

// Renders `frames` of the synth (left channel) in 480-frame blocks.
std::vector<float> run(SynthEngine& s, int frames, double fpb = kFpb120, std::vector<float>* right = nullptr) {
  std::vector<float> L(static_cast<size_t>(frames), 0.f), R(static_cast<size_t>(frames), 0.f);
  for (int f = 0; f < frames; f += 480) {
    const int n = std::min(480, frames - f);
    s.renderTo(L.data() + f, R.data() + f, n, fpb);
  }
  if (right) *right = R;
  return L;
}

// Frequency from positive-going zero crossings (linear interpolation) in [a, b).
double freqOf(const std::vector<float>& x, double a, double b) {
  const size_t i0 = static_cast<size_t>(a * kRate), i1 = static_cast<size_t>(b * kRate);
  double first = -1, last = -1;
  int count = 0;
  for (size_t i = i0 + 1; i < i1 && i < x.size(); ++i)
    if (x[i - 1] < 0.f && x[i] >= 0.f) {
      const double t = static_cast<double>(i - 1) + x[i - 1] / (x[i - 1] - x[i]);
      if (first < 0) first = t;
      last = t;
      ++count;
    }
  if (count < 2) return 0;
  return (count - 1) * kRate / (last - first);
}

float maxStep(const std::vector<float>& x, size_t a, size_t b) {
  float m = 0;
  for (size_t i = std::max<size_t>(a, 1); i < b && i < x.size(); ++i) m = std::max(m, std::fabs(x[i] - x[i - 1]));
  return m;
}

float peak(const std::vector<float>& x, size_t a, size_t b) {
  float m = 0;
  for (size_t i = a; i < b && i < x.size(); ++i) m = std::max(m, std::fabs(x[i]));
  return m;
}

void sineInit(SynthEngine& s) {
  ASSERT_TRUE(s.setParam(kOsc1Wave, normChoice(kWaveSine, kWaveCount)));
  run(s, 2400);  // let smoothing settle
}

}  // namespace

TEST(SynthOsc, SineA4Is440) {
  SynthEngine s(kRate);
  sineInit(s);
  s.noteOn(0, 69, 1.f, kRate);
  auto x = run(s, kRate);
  EXPECT_NEAR(freqOf(x, 0.1, 0.9), 440.0, 0.5);
}

namespace {
// Alias energy (dB re harmonic energy) of `wave` at MIDI 108 (C8), and of the
// naive waveform for comparison.
void aliasAtC8(int wave, double* got, double* naiveDb);
}  // namespace

TEST(SynthOsc, SawAndSquareAliasBelow40dBAtC8) {
  for (int wave : {kWaveSaw, kWaveSquare}) {
    double a = 0, b = 0;
    aliasAtC8(wave, &a, &b);
    std::printf("[ alias ] C8 wave %d: %.1f dB (naive %.1f dB)\n", wave, a, b);
    EXPECT_LT(a, -40.0);
  }
}

namespace {
void aliasAtC8(int wave, double* got, double* naiveDb) {
  const int n = 4096;
  const double f = 440.0 * std::exp2((108 - 69) / 12.0), dt = f / kRate;
  std::vector<float> blep(n), naive(n);
  const int kWave = wave;
  OscState o;
  uint32_t rng = 1;
  double ph = 0;
  for (int i = 0; i < n; ++i) {
    blep[static_cast<size_t>(i)] = oscStep(kWave, o, dt, rng);
    naive[static_cast<size_t>(i)] = kWave == kWaveSaw ? static_cast<float>(2 * ph - 1) : (ph < 0.5 ? 1.f : -1.f);
    ph += dt;
    if (ph >= 1) ph -= 1;
  }
  // Hann-windowed DFT; energy away from true harmonics is aliasing.
  auto aliasDb = [&](const std::vector<float>& x) {
    double harm = 0, alias = 0;
    for (int k = 1; k < n / 2; ++k) {
      double re = 0, im = 0;
      for (int i = 0; i < n; ++i) {
        const double w = 0.5 - 0.5 * std::cos(2 * kPi * i / (n - 1));
        re += w * x[static_cast<size_t>(i)] * std::cos(2 * kPi * k * i / n);
        im -= w * x[static_cast<size_t>(i)] * std::sin(2 * kPi * k * i / n);
      }
      const double p = re * re + im * im, hz = static_cast<double>(k) * kRate / n;
      const double h = hz / f;
      const bool isHarm = std::fabs(h - std::round(h)) * f < 4.0 * kRate / n && std::round(h) >= 1;
      (isHarm ? harm : alias) += p;
    }
    return 10 * std::log10(alias / harm);
  };
  *got = aliasDb(blep);
  *naiveDb = aliasDb(naive);
}
}  // namespace

TEST(SynthEnvelope, StageTimingWithin1ms) {
  Envelope e;
  e.setStages(0, 480, 0, 480, 0.5f, 480);  // 10 ms each
  e.gateOn();
  int reached1 = -1, reachedS = -1;
  for (int i = 0; i < 2000; ++i) {
    const float v = e.next();
    if (reached1 < 0 && v >= 0.9999f) reached1 = i;
    if (reached1 >= 0 && reachedS < 0 && v <= 0.5001f) reachedS = i;
  }
  EXPECT_NEAR(reached1, 480, 48);
  EXPECT_NEAR(reachedS, 960, 48);
  EXPECT_NEAR(e.level(), 0.5f, 1e-4);
  e.gateOff();
  int zero = -1;
  for (int i = 0; i < 2000 && zero < 0; ++i)
    if (e.next() <= 1e-6f) zero = i;
  EXPECT_NEAR(zero, 480, 48);
  EXPECT_TRUE(e.idle());
}

TEST(SynthEnvelope, DelayAndHold) {
  Envelope e;
  e.setStages(240, 48, 480, 48, 0.f, 48);
  e.gateOn();
  int firstNonZero = -1, leftOne = -1;
  for (int i = 0; i < 2000; ++i) {
    const float v = e.next();
    if (firstNonZero < 0 && v > 0) firstNonZero = i;
    if (firstNonZero >= 0 && i > firstNonZero + 48 && leftOne < 0 && v < 0.999f) leftOne = i;
  }
  EXPECT_NEAR(firstNonZero, 240, 48);
  EXPECT_NEAR(leftOne, 240 + 48 + 480, 48);
}

TEST(SynthEnvelope, NoteOffMidAttackContinuesFromLevel) {
  Envelope e;
  e.setStages(0, 4800, 0, 480, 0.8f, 2400);
  e.gateOn();
  float last = 0;
  for (int i = 0; i < 2400; ++i) last = e.next();
  EXPECT_NEAR(last, 0.5f, 0.02f);
  e.gateOff();
  float prev = last, maxJump = 0;
  for (int i = 0; i < 3000; ++i) {
    const float v = e.next();
    EXPECT_LE(v, prev + 1e-6f);
    maxJump = std::max(maxJump, std::fabs(v - prev));
    prev = v;
  }
  EXPECT_LT(maxJump, 0.01f);
  EXPECT_TRUE(e.idle());
}

TEST(SynthFilter, Lp1kAttenuates8kBy18dB) {
  Svf f;
  f.set(1000.f, 0.707f, kRate);
  double in = 0, out = 0;
  for (int i = 0; i < kRate / 2; ++i) {
    const float x = static_cast<float>(std::sin(2 * kPi * 8000 * i / kRate));
    const float y = f.process(x, kFilterLp);
    if (i > kRate / 10) {
      in += x * x;
      out += y * y;
    }
  }
  EXPECT_LT(10 * std::log10(out / in), -18.0);
}

TEST(SynthFilter, ExtremesStayFinite) {
  SynthEngine s(kRate);
  ASSERT_TRUE(s.setParam(kFilterRes, 1.f));
  ASSERT_TRUE(s.setParam(kOsc1Coarse, 1.f));   // +24 st
  ASSERT_TRUE(s.setParam(kOsc1Detune, 1.f));   // 50 cents
  ASSERT_TRUE(s.setParam(kOsc2Level, 1.f));
  ASSERT_TRUE(s.setParam(kOsc2Wave, normChoice(kWaveNoise, kWaveCount)));
  ASSERT_TRUE(s.setParam(kFilterEnvAmt, 1.f));
  ASSERT_TRUE(s.setParam(kFilterKeyTrack, 1.f));
  for (int p : {24, 60, 108, 127}) s.noteOn(0, p, 1.f, kRate * 2);
  float m = 0;
  for (int t : {0, 1, 2, 3}) {
    for (int b = 0; b < 100; ++b) {
      const float c = (t % 2 == 0) ? b / 99.f : 1.f - b / 99.f;
      s.setParam(kFilterType, normChoice(t % 3, kFilterTypeCount));
      s.setParam(kFilterCutoff, c);
      std::vector<float> x = run(s, 480);
      for (float v : x) {
        ASSERT_TRUE(std::isfinite(v));
        m = std::max(m, std::fabs(v));
      }
    }
  }
  EXPECT_LT(m, 50.f);
}

TEST(SynthLfo, PitchDepthTwoSemitones) {
  SynthEngine s(kRate);
  sineInit(s);
  s.setParam(kLfoShape, normChoice(kLfoSquare, kLfoShapeCount));
  s.setParam(kLfoTarget, normChoice(kTargetPitch, kTargetCount));
  s.setParam(kLfoAmount, 1.f);
  s.setParam(kLfoRate, normLfoHz(1.0));
  run(s, 2400);
  s.noteOn(0, 69, 1.f, kRate);
  auto x = run(s, kRate);
  EXPECT_NEAR(freqOf(x, 0.05, 0.45), 440.0 * std::exp2(2 / 12.0), 2.0);
  EXPECT_NEAR(freqOf(x, 0.55, 0.95), 440.0 * std::exp2(-2 / 12.0), 2.0);
}

namespace {
// Period (frames) of a tempo-synced 1/4 square volume LFO, from gain onsets.
double syncedPeriod(SynthEngine& s, double fpb) {
  auto x = run(s, kRate * 2, fpb);
  std::vector<double> onsets;
  bool loud = true;
  for (size_t w = 0; w + 64 <= x.size(); w += 64) {
    const bool l = peak(x, w, w + 64) > 0.05f;
    if (l && !loud) onsets.push_back(static_cast<double>(w));
    loud = l;
  }
  if (onsets.size() < 2) return 0;
  return (onsets.back() - onsets.front()) / static_cast<double>(onsets.size() - 1);
}
}  // namespace

TEST(SynthLfo, TempoSyncFollowsBpm) {
  SynthEngine s(kRate);
  s.setParam(kLfoShape, normChoice(kLfoSquare, kLfoShapeCount));
  s.setParam(kLfoTarget, normChoice(kTargetVolume, kTargetCount));
  s.setParam(kLfoAmount, 1.f);
  s.setParam(kLfoTempo, 1.f);
  s.setParam(kLfoSync, normChoice(kSyncQuarter, kSyncCount));
  s.setParam(kAmpSustain, 1.f);
  run(s, 2400);
  s.noteOn(0, 60, 1.f, kRate * 10);
  EXPECT_NEAR(syncedPeriod(s, kFpb120), 24000.0, 130.0);
  const double fpb140 = kRate * 60.0 / 140.0;
  EXPECT_NEAR(syncedPeriod(s, fpb140), fpb140, 130.0);
}

TEST(SynthVoices, SeventeenthStealsOldestWithFade) {
  SynthEngine s(kRate);
  sineInit(s);
  s.setParam(kAmpSustain, 1.f);
  for (int i = 0; i < 16; ++i) s.noteOn(0, 24 + i, 1.f, kRate * 10);
  auto pre = run(s, 4800);
  EXPECT_EQ(s.activeVoices(), 16);
  const float preStep = maxStep(pre, 2400, 4800);
  s.noteOn(0, 45, 1.f, kRate * 10);
  std::vector<float> x(240, 0.f), r(240, 0.f);  // fade lasts 480 frames
  s.renderTo(x.data(), r.data(), 240, kFpb120);
  EXPECT_EQ(s.activeVoices(), 16);
  EXPECT_EQ(s.fadingVoices(), 1);
  EXPECT_LT(maxStep(x, 0, 240), preStep + 0.03f);
  run(s, 960);
  EXPECT_EQ(s.fadingVoices(), 0);
  EXPECT_EQ(s.activeVoices(), 16);
}

TEST(SynthVoices, MonoGlideReachesTargetAndReturns) {
  SynthEngine s(kRate);
  sineInit(s);
  s.setParam(kMono, 1.f);
  s.setParam(kGlide, normTime(0.1, kGlideMaxSec));
  s.setParam(kAmpSustain, 1.f);
  run(s, 2400);
  s.noteOn(0, 57, 1.f, kRate);  // 220 Hz for 1 s
  auto a = run(s, kRate * 3 / 10);
  s.noteOn(0, 69, 1.f, kRate * 3 / 10);  // overlapping 440 Hz, 0.3 s
  auto b = run(s, kRate * 7 / 10);
  EXPECT_NEAR(freqOf(a, 0.05, 0.29), 220.0, 1.0);
  EXPECT_EQ(s.activeVoices(), 1);
  const double mid = freqOf(b, 0.03, 0.07);
  EXPECT_GT(mid, 240.0);
  EXPECT_LT(mid, 420.0);
  EXPECT_NEAR(freqOf(b, 0.12, 0.28), 440.0, 1.5);  // reached within glide time
  EXPECT_NEAR(freqOf(b, 0.45, 0.65), 220.0, 1.0);  // newer note ended: back
  // Legato: no envelope retrigger, so no dip at the second note-on.
  EXPECT_GT(peak(b, 0, 2400), 0.3f);
}

TEST(SynthVoices, MonoToggleKeepsNoteScheduledInSameBlock) {
  SynthEngine s(kRate);
  sineInit(s);
  s.setParam(kAmpSustain, 1.f);
  run(s, 480);
  s.setParam(kMono, 1.f);       // toggle lands in the same block ...
  s.noteOn(0, 57, 1.f, kRate);  // ... as this note-on
  auto a = run(s, 4800);
  EXPECT_EQ(s.activeVoices(), 1);
  EXPECT_GT(peak(a, 2400, 4800), 0.1f);
}

TEST(SynthParams, SmoothingBoundsLevelJump) {
  SynthEngine s(kRate);
  sineInit(s);
  s.setParam(kAmpSustain, 1.f);
  s.noteOn(0, 45, 1.f, kRate * 2);  // 110 Hz
  auto pre = run(s, 4800);
  const float preStep = maxStep(pre, 2400, 4800);
  s.setParam(kOsc1Level, 0.f);
  auto x = run(s, 4800);
  EXPECT_LT(maxStep(x, 0, 4800), preStep + 0.02f);
  EXPECT_LT(peak(x, 4320, 4800), 0.01f);  // settled after ~90 ms
}

TEST(SynthParams, BadArgsAndMappings) {
  SynthEngine s(kRate);
  EXPECT_FALSE(s.setParam(-1, 0.5f));
  EXPECT_FALSE(s.setParam(kParamCount, 0.5f));
  EXPECT_FALSE(s.setParam(0, 1.5f));
  EXPECT_FALSE(s.setParam(0, -0.1f));
  EXPECT_FALSE(s.setParam(0, std::nanf("")));
  EXPECT_TRUE(s.setParam(kOsc1Level, 0.25f));
  EXPECT_FLOAT_EQ(s.param(kOsc1Level), 0.25f);
  EXPECT_NEAR(cutoffHz(1.f), 20000.0, 1e-3);
  EXPECT_NEAR(cutoffHz(0.f), 20.0, 1e-6);
  EXPECT_NEAR(resonanceQ(0.f), 0.5, 1e-6);
  EXPECT_NEAR(resonanceQ(1.f), 12.0, 1e-4);
  EXPECT_NEAR(lfoHz(0.f), 0.05, 1e-6);
  EXPECT_NEAR(lfoHz(1.f), 30.0, 1e-3);
  EXPECT_NEAR(timeSec(kDefaults[kAmpDecay], kEnvMaxSec), 0.3, 1e-3);
  EXPECT_NEAR(timeSec(kDefaults[kAmpRelease], kEnvMaxSec), 0.2, 1e-3);
  EXPECT_NEAR(timeSec(kDefaults[kAmpAttack], kEnvMaxSec), 0.002, 1e-4);
  EXPECT_EQ(choice(kDefaults[kOsc1Wave], kWaveCount), kWaveSaw);
  EXPECT_EQ(choice(kDefaults[kOsc3Wave], kWaveCount), kWaveSquare);
}

TEST(SynthPerf, SixteenVoicesThreeOscBlock) {
  SynthEngine s(kRate);
  for (int o = 0; o < 3; ++o) {
    s.setParam(kOsc1Level + o * kOscStride, 1.f);
    s.setParam(kOsc1Detune + o * kOscStride, 1.f);
  }
  s.setParam(kFilterCutoff, 0.6f);
  s.setParam(kLfoAmount, 0.5f);
  s.setParam(kLfoTarget, normChoice(kTargetCutoff, kTargetCount));
  for (int i = 0; i < 16; ++i) s.noteOn(0, 40 + i * 3, 1.f, kRate * 100);
  std::vector<float> L(512), R(512);
  s.renderTo(L.data(), R.data(), 512, kFpb120);
  const int blocks = 100;
  const auto t0 = std::chrono::steady_clock::now();
  for (int b = 0; b < blocks; ++b) s.renderTo(L.data(), R.data(), 512, kFpb120);
  const double ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / blocks;
  std::printf("[ bench ] 16 voices x 3 osc, 512 frames: %.3f ms/block\n", ms);
  EXPECT_EQ(s.activeVoices(), 16);
  EXPECT_LT(ms, 10.0);  // loose (unoptimised Debug); target < 1 ms optimised
}

TEST(SynthPerf, SixteenHighVoicesAdditive) {
  SynthEngine s(kRate);
  for (int o = 0; o < 3; ++o) {
    s.setParam(kOsc1Level + o * kOscStride, 1.f);
    s.setParam(kOsc1Detune + o * kOscStride, 1.f);
  }
  for (int i = 0; i < 16; ++i) s.noteOn(0, 92 + i, 1.f, kRate * 100);  // ~1.7-6.6 kHz
  std::vector<float> L(512), R(512);
  s.renderTo(L.data(), R.data(), 512, kFpb120);
  const auto t0 = std::chrono::steady_clock::now();
  for (int b = 0; b < 50; ++b) s.renderTo(L.data(), R.data(), 512, kFpb120);
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 50;
  std::printf("[ bench ] 16 high voices x 3 osc (additive), 512 frames: %.3f ms/block\n", ms);
  for (float v : L) ASSERT_TRUE(std::isfinite(v));
  EXPECT_LT(ms, 10.0);
}
