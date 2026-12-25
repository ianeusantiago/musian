#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <vector>

#include "core/loudness.h"
#include "core/spectrum.h"

// Analysis behind the visualizers (plan 31): the values a meter shows.
using musian::kFloorDb;
using musian::LoudnessMeter;
using musian::SpectrumAnalyzer;

namespace {
constexpr double kPi = 3.14159265358979323846;
double amp(double db) { return std::pow(10.0, db / 20.0); }

// Interleaved sine; `right` scales the right side (-1 opposite phase, 0 left only).
std::vector<float> sine(int rate, double hz, double db, double seconds, double right = 1.0, double phase = 0.0) {
  std::vector<float> x(static_cast<size_t>(rate * seconds) * 2);
  for (size_t f = 0; f < x.size() / 2; ++f) {
    const double v = amp(db) * std::sin(2 * kPi * hz * static_cast<double>(f) / rate + phase);
    x[f * 2] = static_cast<float>(v);
    x[f * 2 + 1] = static_cast<float>(v * right);
  }
  return x;
}
void feed(LoudnessMeter& m, const std::vector<float>& x, int block = 777) {
  const int n = static_cast<int>(x.size() / 2);
  for (int f = 0; f < n; f += block) m.process(x.data() + f * 2, std::min(block, n - f));
}
float binHz(int b, int bins) { return static_cast<float>(20.0 * std::pow(1000.0, static_cast<double>(b) / (bins - 1))); }
int binOf(double hz, int bins) { return static_cast<int>(std::lround(std::log(hz / 20.0) / std::log(1000.0) * (bins - 1))); }

std::vector<float> spectrum(int rate, const std::vector<float>& x, int size, int bins) {
  SpectrumAnalyzer a;
  std::vector<float> db(static_cast<size_t>(bins), 1.f);
  EXPECT_TRUE(a.compute(x.data() + (x.size() - static_cast<size_t>(size) * 2), size, rate, db.data(), bins));
  return db;
}
}  // namespace

TEST(Spectrum, SineReadsItsLevelAtItsFrequency) {
  for (int rate : {44100, 48000, 96000})
    for (int size : {2048, 4096, 8192})
      for (int bins : {64, 200, 512})
        for (double hz : {997.0, 1000.0, 1011.7, 5000.0, 12345.0}) {
          SCOPED_TRACE(testing::Message() << rate << " " << size << " " << bins << " " << hz);
          const auto db = spectrum(rate, sine(rate, hz, -6.0, 0.25), size, bins);
          const auto top = std::max_element(db.begin(), db.end());
          EXPECT_NEAR(*top, -6.0, 0.1);
          EXPECT_LE(std::abs(static_cast<int>(top - db.begin()) - binOf(hz, bins)), 1);
        }
}

TEST(Spectrum, LowNotesAndFarBins) {
  const auto db = spectrum(48000, sine(48000, 60, -12.0, 0.5), 8192, 300);
  const auto top = std::max_element(db.begin(), db.end());
  EXPECT_NEAR(*top, -12.0, 0.1);
  EXPECT_NEAR(binHz(static_cast<int>(top - db.begin()), 300), 60.0, 2.0);
  EXPECT_LT(db[static_cast<size_t>(binOf(5000, 300))], -90.f);
}

TEST(Spectrum, OnePhaseOppositePhaseOneSideAndSilence) {
  for (double right : {1.0, -1.0, 0.0}) {
    const auto db = spectrum(48000, sine(48000, 1000, -6.0, 0.25, right), 4096, 200);
    EXPECT_NEAR(*std::max_element(db.begin(), db.end()), -6.0, 0.1) << right;
  }
  for (float v : spectrum(48000, std::vector<float>(16384, 0.f), 4096, 200)) EXPECT_EQ(v, kFloorDb);
}

TEST(Spectrum, AboveNyquistIsSilentAndBadArgsAreRefused) {
  const auto db = spectrum(22050, sine(22050, 1000, 0.0, 0.5), 2048, 128);
  EXPECT_EQ(db.back(), kFloorDb);
  SpectrumAnalyzer a;
  std::vector<float> x(16384), out(64);
  EXPECT_FALSE(a.compute(x.data(), 1000, 48000, out.data(), 64));
  EXPECT_FALSE(a.compute(x.data(), 1024, 48000, out.data(), 64));
  EXPECT_FALSE(a.compute(x.data(), 2048, 48000, out.data(), 1));
  EXPECT_FALSE(a.compute(x.data(), 2048, 48000, nullptr, 64));
}

// EBU Tech 3341 case 1: a stereo 1 kHz sine at -23 dBFS reads -23 LUFS.
TEST(Loudness, StereoSineReadsItsLevel) {
  for (int rate : {44100, 48000, 96000})
    for (double db : {-23.0, -33.0}) {
      SCOPED_TRACE(testing::Message() << rate << " " << db);
      LoudnessMeter m(rate);
      feed(m, sine(rate, 1000, db, 5));
      const auto v = m.values();
      EXPECT_NEAR(v.momentary, db, 0.1);
      EXPECT_NEAR(v.shortTerm, db, 0.1);
      EXPECT_NEAR(v.integrated, db, 0.1);
      EXPECT_NEAR(v.truePeak, db, 0.1);
      EXPECT_NEAR(v.peak[0], db, 0.1);
      EXPECT_NEAR(v.rms[1], db - 3.01, 0.1);
    }
}

// Gain of the two filters as BS.1770-4 prints them (tables 1 and 2, 48 kHz).
// They stand for one analogue curve, so other rates must follow it too.
static double weightDb(double hz) {
  const auto gain = [hz](double b0, double b1, double b2, double a1, double a2) {
    const double w = 2 * kPi * hz / 48000;
    const auto mag2 = [w](double x0, double x1, double x2) {
      const double re = x0 + x1 * std::cos(w) + x2 * std::cos(2 * w), im = x1 * std::sin(w) + x2 * std::sin(2 * w);
      return re * re + im * im;
    };
    return 10 * std::log10(mag2(b0, b1, b2) / mag2(1, a1, a2));
  };
  return gain(1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585) +
         gain(1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621);
}

TEST(Loudness, KWeightingFollowsTheStandard) {
  EXPECT_NEAR(weightDb(1000), 0.691, 0.01);
  EXPECT_LT(weightDb(30), -6.0);
  for (int rate : {44100, 48000, 96000})
    for (double hz : {30.0, 38.0, 100.0, 1000.0, 4000.0, 10000.0}) {
      SCOPED_TRACE(testing::Message() << rate << " " << hz);
      LoudnessMeter m(rate);
      feed(m, sine(rate, hz, -20, 4));
      EXPECT_NEAR(m.values().momentary, -20 - 0.691 + weightDb(hz), 0.05);
      EXPECT_NEAR(m.values().integrated, -20 - 0.691 + weightDb(hz), 0.1);
    }
}

TEST(Loudness, OneSideIsThreeDbLessAndPhaseDoesNotMatter) {
  LoudnessMeter one(48000), opposite(48000);
  feed(one, sine(48000, 1000, -20, 4, 0.0));
  feed(opposite, sine(48000, 1000, -20, 4, -1.0));
  EXPECT_NEAR(one.values().integrated, -23.01, 0.1);
  EXPECT_NEAR(opposite.values().integrated, -20.0, 0.1);
  EXPECT_EQ(one.values().peak[1], kFloorDb);
}

TEST(Loudness, SilenceReadsTheFloor) {
  LoudnessMeter m(48000);
  auto all = [&] {
    const auto v = m.values();
    return std::vector<float>{v.momentary, v.shortTerm, v.integrated, v.truePeak, v.peak[0], v.peak[1], v.rms[0], v.rms[1]};
  };
  for (float v : all()) EXPECT_EQ(v, kFloorDb);
  feed(m, std::vector<float>(48000 * 8, 0.f));
  for (float v : all()) EXPECT_EQ(v, kFloorDb);
}

// EBU Tech 3341 case 3: the quiet parts are gated out.
TEST(Loudness, IntegratedIsGated) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -36, 10));
  feed(m, sine(48000, 1000, -23, 60));
  feed(m, sine(48000, 1000, -36, 10));
  EXPECT_NEAR(m.values().integrated, -23.0, 0.1);
  // Silence (under -70 LUFS) never counts.
  feed(m, std::vector<float>(48000 * 2 * 20, 0.f));
  EXPECT_NEAR(m.values().integrated, -23.0, 0.1);
  EXPECT_EQ(m.values().momentary, kFloorDb);
}

// EBU Tech 3341 case 5: the relative gate keeps a part 6 LU below the rest.
TEST(Loudness, RelativeGateKeepsNearParts) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -26, 20));
  feed(m, sine(48000, 1000, -20, 20.1));
  feed(m, sine(48000, 1000, -26, 20));
  EXPECT_NEAR(m.values().integrated, -23.0, 0.1);
}

// A part 8 LU under the mean still counts (the gate is at -10 LU).
TEST(Loudness, RelativeGateIsTenLu) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -20, 60));
  feed(m, sine(48000, 1000, -28.5, 10));
  EXPECT_NEAR(m.values().integrated, 10 * std::log10((60 * 0.01 + 10 * std::pow(10, -2.85)) / 70), 0.05);
}

TEST(Loudness, WindowsFollowTheSound) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -20, 3));
  feed(m, sine(48000, 1000, -40, 0.5));
  EXPECT_NEAR(m.values().momentary, -40.0, 0.1);
  EXPECT_GT(m.values().shortTerm, -21.5f);
}

// The samples of a sine at a quarter of the rate, 45 degrees off, all sit at
// 0.707 of its peak.
TEST(Loudness, TruePeakSeesBetweenSamples) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 12000, -6, 1, 1.0, kPi / 4));
  EXPECT_NEAR(m.values().peak[0], -9.01, 0.05);
  EXPECT_NEAR(m.values().truePeak, -6.0, 0.25);
}

// Measuring starts inside a sound: no sample of it is a step up from zero.
TEST(Loudness, TruePeakIsTrueFromTheFirstSample) {
  for (int rate : {44100, 48000, 96000})
    for (double hz : {50.0, 1000.0, 5000.0})
      for (int phase = 0; phase < 16; ++phase) {
        SCOPED_TRACE(testing::Message() << rate << " " << hz << " " << phase);
        const auto x = sine(rate, hz, 0, 0.1, 1.0, 2 * kPi * phase / 16);
        LoudnessMeter start(rate), gap(rate), reset(rate);
        feed(start, x);
        EXPECT_LT(start.values().truePeak, 0.15f);
        feed(gap, sine(rate, hz, -20, 0.1));
        gap.gap();
        feed(gap, x);
        EXPECT_LT(gap.values().truePeak, 0.15f);
        feed(reset, x);
        reset.reset();
        feed(reset, x);
        EXPECT_LT(reset.values().truePeak, 0.15f);
      }
}

TEST(Loudness, ResetKeepsTheMovingValues) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -10, 4.05));
  m.reset();
  EXPECT_NEAR(m.values().momentary, -10.0, 0.1);
  EXPECT_NEAR(m.values().shortTerm, -10.0, 0.1);
  EXPECT_NEAR(m.values().rms[0], -13.0, 0.1);
  EXPECT_EQ(m.values().integrated, kFloorDb);
  EXPECT_EQ(m.values().truePeak, kFloorDb);
  // Nothing from before counts again, not even in a block across the reset.
  feed(m, sine(48000, 1000, -30, 3));
  EXPECT_NEAR(m.values().integrated, -30.0, 0.1);
  EXPECT_NEAR(m.values().truePeak, -30.0, 0.1);
}

TEST(Loudness, ShortTermIsRightBeforeThreeSeconds) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -20, 1));
  EXPECT_NEAR(m.values().shortTerm, -20.0, 0.1);
}

TEST(Loudness, TruePeakAndIntegratedHoldUntilReset) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -3, 2));
  feed(m, sine(48000, 1000, -30, 2));
  EXPECT_NEAR(m.values().truePeak, -3.0, 0.1);
  EXPECT_NEAR(m.values().peak[0], -30.0, 0.1);
  m.reset();
  EXPECT_EQ(m.values().truePeak, kFloorDb);
  EXPECT_EQ(m.values().integrated, kFloorDb);
  feed(m, sine(48000, 1000, -30, 2));
  EXPECT_NEAR(m.values().truePeak, -30.0, 0.1);
  EXPECT_NEAR(m.values().integrated, -30.0, 0.1);
}

TEST(Loudness, BlockSizeDoesNotMatter) {
  const auto x = sine(48000, 440, -14, 3.33, 0.5);
  LoudnessMeter a(48000), b(48000);
  feed(a, x, 1);
  feed(b, x, 4096);
  EXPECT_EQ(a.values().momentary, b.values().momentary);
  EXPECT_EQ(a.values().integrated, b.values().integrated);
  EXPECT_EQ(a.values().truePeak, b.values().truePeak);
}

// A reader that lost audio does not mix the two sides of the hole in a block.
TEST(Loudness, GapStartsNewWindows) {
  LoudnessMeter m(48000);
  feed(m, sine(48000, 1000, -20, 2));
  m.gap();
  EXPECT_EQ(m.values().momentary, kFloorDb);
  EXPECT_NEAR(m.values().integrated, -20.0, 0.1);
  feed(m, sine(48000, 1000, -20, 2));
  EXPECT_NEAR(m.values().integrated, -20.0, 0.1);
}
