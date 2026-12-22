// Effects part 2: chorus, flanger, phaser, saturation, bitcrusher, utility.
#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <random>
#include <set>
#include <stdexcept>
#include <vector>

#include "core/mixer.h"
#include "fx/effect.h"
#include "fx/fx_factory.h"

namespace {

using musian::Effect;
constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

enum { kChorus = 11, kFlanger, kPhaser, kSat, kCrush, kUtil };
constexpr int kAll[] = {kChorus, kFlanger, kPhaser, kSat, kCrush, kUtil};

struct Stereo {
  std::vector<float> l, r;
  bool operator==(const Stereo& o) const {
    return l.size() == o.l.size() && std::memcmp(l.data(), o.l.data(), l.size() * sizeof(float)) == 0 &&
           std::memcmp(r.data(), o.r.data(), r.size() * sizeof(float)) == 0;
  }
};

std::unique_ptr<Effect> fx(int type, int rate = kRate) {
  auto e = musian::makeEffect(type, rate);
  if (!e) throw std::runtime_error("effect type " + std::to_string(type) + " is not available");
  return e;
}

void set(Effect& e, std::initializer_list<std::pair<int, float>> ps) {
  for (const auto& [k, v] : ps) e.setParam(k, v);
  e.reset();
}

Stereo run(Effect& e, Stereo x, const std::vector<int>& blocks = {512}) {
  const musian::ScopedFlushDenormals ftz;  // as the engine's render does
  size_t b = 0;
  for (size_t f = 0; f < x.l.size();) {
    const int n = static_cast<int>(std::min<size_t>(blocks[b++ % blocks.size()], x.l.size() - f));
    e.process(x.l.data() + f, x.r.data() + f, n);
    f += n;
  }
  return x;
}

std::vector<float> sine(double hz, double amp, int frames, int rate = kRate) {
  std::vector<float> v(frames);
  for (int i = 0; i < frames; ++i) v[i] = static_cast<float>(amp * std::sin(2 * kPi * hz * i / rate));
  return v;
}
Stereo both(std::vector<float> v) { return {v, v}; }
Stereo noise(int frames, float amp = 1.f, unsigned seed = 3) {
  std::mt19937 rng(seed);
  std::uniform_real_distribution<float> u(-amp, amp);
  Stereo s{std::vector<float>(frames), std::vector<float>(frames)};
  for (int i = 0; i < frames; ++i) {
    s.l[i] = u(rng);
    s.r[i] = u(rng);
  }
  return s;
}
double peak(const std::vector<float>& v, size_t from, size_t to) {
  double p = 0;
  for (size_t i = from; i < to; ++i) p = std::max(p, std::fabs(double(v[i])));
  return p;
}
double mean(const std::vector<float>& v, size_t from, size_t to) {
  double s = 0;
  for (size_t i = from; i < to; ++i) s += v[i];
  return s / double(to - from);
}
double db(double x) { return 20 * std::log10(std::max(x, 1e-12)); }
double mag(const std::vector<float>& v, double hz, size_t from, size_t to, int rate = kRate) {
  double re = 0, im = 0;
  for (size_t i = from; i < to; ++i) {
    re += v[i] * std::cos(2 * kPi * hz * double(i) / rate);
    im += v[i] * std::sin(2 * kPi * hz * double(i) / rate);
  }
  return 2 * std::sqrt(re * re + im * im) / double(to - from);
}
// Normalised value of x on a log range.
float logv(double x, double lo, double hi) { return static_cast<float>(std::log(x / lo) / std::log(hi / lo)); }

// Delay in ms over time (one value per 10 ms) of a 100 % wet 100 Hz tone,
// from its unwrapped phase.
std::vector<double> delayCurve(const std::vector<float>& y) {
  const int w = kRate / 100;
  std::vector<double> d;
  double prev = 0, turns = 0;
  for (size_t f = 0; f + w <= y.size(); f += w) {
    double re = 0, im = 0;
    for (int i = 0; i < w; ++i) {
      const double a = 2 * kPi * 100.0 * double(f + i) / kRate;
      re += y[f + i] * std::sin(a);
      im -= y[f + i] * std::cos(a);
    }
    double ph = std::atan2(im, re) / (2 * kPi);  // delay in periods of 10 ms
    while (ph + turns - prev > 0.5) turns -= 1;
    while (ph + turns - prev < -0.5) turns += 1;
    prev = ph + turns;
    d.push_back(prev * 10.0);
  }
  return d;
}
// Amplitude of the hz component of a curve sampled every 10 ms.
double curveAmp(const std::vector<double>& c, double hz) {
  double m = 0, re = 0, im = 0;
  for (double v : c) m += v / double(c.size());
  for (size_t i = 0; i < c.size(); ++i) {
    re += (c[i] - m) * std::cos(2 * kPi * hz * double(i) * 0.01);
    im += (c[i] - m) * std::sin(2 * kPi * hz * double(i) * 0.01);
  }
  return 2 * std::hypot(re, im) / double(c.size());
}
// Largest second difference: a step of height h shows up as about h.
double click(const std::vector<float>& y, size_t from) {
  double m = 0;
  for (size_t i = from + 2; i < y.size(); ++i)
    m = std::max(m, std::fabs(double(y[i]) - 2.0 * y[i - 1] + y[i - 2]));
  return m;
}

}  // namespace

// ---- Registry ----

TEST(Fx2, IdsAndCounts) {
  const int counts[] = {6, 5, 6, 4, 4, 7};
  for (int i = 0; i < 6; ++i) {
    EXPECT_EQ(musian::fxParamCount(kAll[i]), counts[i]) << kAll[i];
    auto e = musian::makeEffect(kAll[i], kRate);
    ASSERT_NE(e, nullptr) << kAll[i];
    EXPECT_EQ(e->type(), kAll[i]);
    EXPECT_EQ(e->paramCount(), counts[i]);
  }
  EXPECT_EQ(musian::fxParamCount(17), -1);
  EXPECT_EQ(musian::makeEffect(17, kRate), nullptr);
}

TEST(Fx2, Defaults) {
  const std::vector<std::vector<float>> want = {
      {logv(0.8, 0.05, 8), 0.5f, 10.f / 35.f, 1.f / 3.f, 1.f, 0.5f},
      {logv(0.3, 0.05, 8), 0.6f, logv(1, 0.1, 10), 1.45f / 1.9f, 0.5f},
      {logv(0.5, 0.05, 8), 0.5f, logv(800, 100, 4000), 0.2f, 0.4f / 0.95f, 0.5f},
      {1.f / 3.f, 0.f, 0.5f, 0.375f},
      {7.f / 15.f, logv(4, 1, 50), 0.f, 0.5f},
      {0.5f, 0.5f, 0.5f, 0.f, 0.f, 0.f, 0.f}};
  for (int i = 0; i < 6; ++i) {
    auto e = fx(kAll[i]);
    for (size_t k = 0; k < want[i].size(); ++k)
      EXPECT_NEAR(e->param(int(k)), want[i][k], 1e-6) << kAll[i] << "/" << k;
  }
}

// ---- Common ----

TEST(Fx2, OutputIndependentOfBlockSize) {
  const auto x = noise(20011, 0.8f);
  for (const int t : kAll) {
    auto a = fx(t), b = fx(t);
    for (int k = 0; k < a->paramCount(); ++k) {  // moving smoothers too
      a->setParam(k, 0.9f);
      b->setParam(k, 0.9f);
    }
    EXPECT_TRUE(run(*a, x) == run(*b, x, {1, 7, 333, 64, 13, 511})) << t;
  }
}

TEST(Fx2, ResetRestartsIdentically) {
  const auto x = noise(9000, 0.8f);
  for (const int t : kAll) {
    auto e = fx(t);
    const auto a = run(*e, x);
    e->reset();
    EXPECT_TRUE(run(*e, x) == a) << t;
  }
}

TEST(Fx2, ExtremesStayBoundedAndSilenceIsClean) {
  for (const int rate : {44100, 48000, 96000})
    for (const int t : kAll)
      for (const float v : {0.f, 0.37f, 1.f}) {
        // +24 dB output (x15.9); Saturation adds +6 dB tilt and phase dispersion.
        const float bound = t == kSat ? 128.f : t == kCrush || t == kUtil ? 32.f : 4.f;
        auto e = fx(t, rate);
        for (int k = 0; k < e->paramCount(); ++k) e->setParam(k, v);
        e->reset();
        const auto quiet = run(*e, both(std::vector<float>(2000, 0.f)));
        EXPECT_EQ(peak(quiet.l, 0, 2000) + peak(quiet.r, 0, 2000), 0.0) << t;
        const auto y = run(*e, noise(rate / 2));
        const auto tail = run(*e, both(std::vector<float>(rate / 4, 0.f)));
        for (const auto* c : {&y.l, &y.r, &tail.l, &tail.r})
          for (const float s : *c) {
            ASSERT_TRUE(std::isfinite(s)) << t << " " << v;
            ASSERT_LT(std::fabs(s), bound) << t << " " << v;
            ASSERT_NE(std::fpclassify(s), FP_SUBNORMAL) << t << " " << v;
          }
      }
}

TEST(Fx2, ParamJumpsAreSmoothed) {
  const auto x = both(sine(110, 0.25, kRate / 2));
  for (const int t : {int(kChorus), int(kFlanger), int(kPhaser), int(kSat), int(kUtil)}) {
    const int count = fx(t)->paramCount();
    for (int k = 0; k < count; ++k)
      for (const float to : {0.f, 1.f}) {
        auto e = fx(t);
        e->setParam(k, 1.f - to);
        e->reset();
        // Saturation drive (x63) and output (x16) multiply the slope of the sine.
        const float amp = t == kSat && (k == 0 || k == 3) ? 0.04f : 1.f;
        auto q = x;
        for (auto* c : {&q.l, &q.r})
          for (auto& s : *c) s *= amp;
        auto y = run(*e, q);
        const float last = y.l.back(), lastR = y.r.back();
        e->setParam(k, to);
        y = run(*e, q);
        double d = std::max(std::fabs(double(y.l[0]) - last), std::fabs(double(y.r[0]) - lastR));
        for (size_t i = 1; i < y.l.size(); ++i)
          d = std::max({d, std::fabs(double(y.l[i]) - y.l[i - 1]), std::fabs(double(y.r[i]) - y.r[i - 1])});
        EXPECT_LT(d, 0.06) << t << "/" << k << " -> " << to;
      }
  }
}

TEST(Fx2, BitcrusherOutputJumpIsSmoothed) {
  const auto x = both(sine(110, 0.01, kRate / 2));
  for (const float to : {0.f, 1.f}) {
    auto e = fx(kCrush);
    set(*e, {{0, 1.f}, {1, 0.f}, {3, 1.f - to}});
    auto y = run(*e, x).l;
    e->setParam(3, to);
    const auto z = run(*e, x).l;
    y.insert(y.end(), z.begin(), z.end());
    double d = 0;
    for (size_t i = 1; i < y.size(); ++i) d = std::max(d, std::fabs(double(y[i]) - y[i - 1]));
    EXPECT_LT(d, 0.01) << to;
  }
}

TEST(Fx2, SaturationTailEndsInExactSilence) {
  auto e = fx(kSat);
  run(*e, noise(kRate));
  const auto y = run(*e, both(std::vector<float>(kRate * 4, 0.f)));
  EXPECT_EQ(peak(y.l, kRate * 3, kRate * 4), 0.0);
}

// ---- Chorus ----

TEST(Fx2, ChorusModulatesAtItsRateAroundTheDelay) {
  for (const double hz : {0.5, 2.0}) {
    auto e = fx(kChorus);
    // 1 voice, no spread, wet only, 20 ms.
    set(*e, {{0, logv(hz, 0.05, 8)}, {1, 0.5f}, {2, 15.f / 35.f}, {3, 0.f}, {4, 0.f}, {5, 1.f}});
    const auto y = run(*e, both(sine(100, 0.5, kRate * 5)));
    auto c = delayCurve(y.l);
    c.erase(c.begin(), c.begin() + 100);
    EXPECT_NEAR(curveAmp(c, hz), 2.0, 0.15) << hz;  // depth 50 % = +-2 ms
    EXPECT_LT(curveAmp(c, hz * 1.5), 0.2) << hz;
    double m = 0;
    for (double v : c) m += v / double(c.size());
    EXPECT_NEAR(std::fmod(m + 100.0, 10.0), 0.0 + (std::fmod(m + 100.0, 10.0) > 5 ? 10.0 : 0.0), 0.3) << hz;
  }
}

TEST(Fx2, ChorusDepthZeroIsAPlainDelay) {
  auto e = fx(kChorus);
  set(*e, {{1, 0.f}, {2, 15.f / 35.f}, {3, 0.f}, {5, 1.f}});
  std::vector<float> x(4000, 0.f);
  x[0] = 1.f;
  const auto y = run(*e, both(x));
  EXPECT_NEAR(y.l[960], 1.f, 0.01);  // 20 ms
  EXPECT_LT(peak(y.l, 0, 955), 1e-6);
}

TEST(Fx2, ChorusVoicesAddTaps) {
  std::vector<float> x(4000, 0.f);
  x[0] = 1.f;
  for (int voices = 1; voices <= 4; ++voices) {
    auto e = fx(kChorus);
    set(*e, {{1, 0.f}, {2, 15.f / 35.f}, {3, float(voices - 1) / 3.f}, {5, 1.f}});
    const auto y = run(*e, both(x));
    int taps = 0;
    for (size_t i = 1; i + 1 < y.l.size(); ++i)
      if (y.l[i] > 0.2f && y.l[i] >= y.l[i - 1] && y.l[i] > y.l[i + 1]) ++taps;
    EXPECT_EQ(taps, voices);
  }
}

TEST(Fx2, ChorusSpreadAndMix) {
  const auto x = both(sine(440, 0.5, kRate));
  for (int voices = 1; voices <= 4; ++voices) {
    auto e = fx(kChorus);
    set(*e, {{3, float(voices - 1) / 3.f}, {4, 0.f}});
    auto y = run(*e, x);
    EXPECT_EQ(std::memcmp(y.l.data(), y.r.data(), y.l.size() * sizeof(float)), 0);
    set(*e, {{4, 1.f}});
    y = run(*e, x);
    double diff = 0;
    for (size_t i = 0; i < y.l.size(); ++i) diff = std::max(diff, std::fabs(double(y.l[i]) - y.r[i]));
    EXPECT_GT(diff, 0.1) << voices;
  }
  auto e = fx(kChorus);
  set(*e, {{5, 0.f}});
  EXPECT_TRUE(run(*e, x) == x);  // mix 0 = dry
  std::vector<float> imp(100, 0.f);
  imp[0] = 1.f;
  auto d = fx(kChorus);
  EXPECT_FLOAT_EQ(run(*d, both(imp)).l[0], 0.5f);  // 50/50 at default
}

// ---- Flanger ----

TEST(Fx2, FlangerCombNotchesAndSweep) {
  auto e = fx(kFlanger);
  // Still: 1 ms, no feedback -> notches at 500, 1500, 2500 Hz; peaks at 1000, 2000.
  set(*e, {{1, 0.f}, {2, 0.5f}, {3, 0.5f}});
  std::vector<float> x(kRate, 0.f);
  x[100] = 1.f;
  auto y = run(*e, both(x));
  const double unit = 2.0 / kRate;  // mag() of an impulse
  for (const double hz : {500.0, 1500.0, 2500.0}) EXPECT_LT(db(mag(y.l, hz, 0, x.size()) / unit), -40) << hz;
  for (const double hz : {1000.0, 2000.0}) EXPECT_NEAR(db(mag(y.l, hz, 0, x.size()) / unit), 0, 0.1) << hz;

  // Sweeping: a 500 Hz tone is amplitude modulated at the LFO rate.
  set(*e, {{0, logv(2, 0.05, 8)}, {1, 0.2f}, {2, 0.5f}, {3, 0.5f}});
  y = run(*e, both(sine(500, 0.5, kRate * 5)));
  std::vector<double> env;
  for (size_t f = kRate; f + 480 <= y.l.size(); f += 480) env.push_back(peak(y.l, f, f + 480));
  EXPECT_GT(curveAmp(env, 2.0), 0.1);
  EXPECT_LT(curveAmp(env, 1.0), 0.01);
}

TEST(Fx2, FlangerStereoPhase) {
  const auto x = noise(kRate / 2);
  const auto m = both(x.l);
  auto e = fx(kFlanger);
  set(*e, {{4, 0.f}});
  auto y = run(*e, m);
  EXPECT_EQ(std::memcmp(y.l.data(), y.r.data(), y.l.size() * sizeof(float)), 0);
  set(*e, {{4, 1.f}});
  y = run(*e, m);
  EXPECT_NE(std::memcmp(y.l.data(), y.r.data(), y.l.size() * sizeof(float)), 0);
}

TEST(Fx2, FlangerFeedbackSignAndResonance) {
  std::vector<float> x(kRate, 0.f);
  x[0] = 1.f;
  for (const float fb : {0.f, 1.f}) {
    auto e = fx(kFlanger);
    set(*e, {{1, 0.f}, {2, 0.5f}, {3, fb}});
    const auto y = run(*e, both(x));
    EXPECT_NEAR(y.l[48], 0.5f, 0.01);
    EXPECT_NEAR(y.l[96], fb > 0.5f ? 0.475f : -0.475f, 0.01);
  }
}

// Review Focus 1.
TEST(Fx2, FlangerFullFeedbackBoundedForAMinuteThenDecays) {
  for (const float fb : {0.f, 1.f}) {
    auto e = fx(kFlanger);
    set(*e, {{3, fb}});
    const auto n = noise(kRate);
    auto s = both(sine(1000, 1.0, kRate));
    for (int sec = 0; sec < 60; ++sec) {
      const auto y = run(*e, sec % 2 ? n : s);
      for (size_t i = 0; i < y.l.size(); ++i) {
        ASSERT_TRUE(std::isfinite(y.l[i]) && std::isfinite(y.r[i]));
        ASSERT_LT(std::max(std::fabs(y.l[i]), std::fabs(y.r[i])), 4.f);
      }
    }
    const auto tail = run(*e, both(std::vector<float>(kRate * 6, 0.f)));
    EXPECT_LT(db(peak(tail.l, kRate * 5, kRate * 6)), -120.0);
    EXPECT_LT(db(peak(tail.r, kRate * 5, kRate * 6)), -120.0);
  }
}

// ---- Phaser ----

TEST(Fx2, PhaserNotchCountAndPlaces) {
  for (const float fb : {0.f, 0.6f})
    for (int st = 2; st <= 12; st += 2) {
      auto e = fx(kPhaser);
      set(*e, {{1, 0.f}, {2, logv(1000, 100, 4000)}, {3, float(st - 2) / 10.f}, {4, fb}});
      std::vector<float> x(8192, 0.f);
      x[0] = 1.f;
      const auto y = run(*e, both(x));
      std::vector<double> f, g;
      for (double hz = 40; hz < 20000; hz *= 1.004) {
        f.push_back(hz);
        g.push_back(db(mag(y.l, hz, 0, x.size()) * kRate / 2 * (8192.0 / kRate)));
      }
      std::vector<double> notches;
      for (size_t i = 1; i + 1 < g.size(); ++i)
        if (g[i] < -25 && g[i] <= g[i - 1] && g[i] < g[i + 1]) notches.push_back(f[i]);
      ASSERT_EQ(int(notches.size()), st / 2) << st << " fb " << fb;
      for (int k = 0; k < st / 2; ++k) {
        const double want =
            kRate / kPi * std::atan(std::tan(kPi * 1000 / kRate) * std::tan((2 * k + 1) * kPi / (2.0 * st)));
        EXPECT_NEAR(notches[k] / want, 1.0, 0.01) << st;
      }
    }
}

TEST(Fx2, PhaserSweepsAtItsRateAndStereoPhase) {
  auto e = fx(kPhaser);
  set(*e, {{0, logv(2, 0.05, 8)}, {4, 0.f}, {5, 1.f}});
  const auto y = run(*e, both(sine(1300, 0.5, kRate * 5)));
  std::vector<double> el, er;
  for (size_t f = kRate; f + 480 <= y.l.size(); f += 480) {
    el.push_back(peak(y.l, f, f + 480));
    er.push_back(peak(y.r, f, f + 480));
  }
  // The envelope repeats every 0.5 s and not every 0.25 s.
  double same = 0, half = 0, lr = 0, lrShift = 0;
  for (size_t i = 0; i + 50 < el.size(); ++i) {
    same = std::max(same, std::fabs(el[i] - el[i + 50]));
    half = std::max(half, std::fabs(el[i] - el[i + 25]));
    lr = std::max(lr, std::fabs(el[i] - er[i]));
    lrShift = std::max(lrShift, std::fabs(el[i + 25] - er[i]));  // 180 degrees = half a period
  }
  EXPECT_GT(peak(y.l, kRate, y.l.size()), 0.3);
  EXPECT_LT(same, 0.01);
  EXPECT_GT(half, 0.05);
  EXPECT_GT(lr, 0.05);
  EXPECT_LT(lrShift, 0.01);
  set(*e, {{5, 0.f}});
  const auto z = run(*e, both(sine(800, 0.5, kRate)));
  EXPECT_EQ(std::memcmp(z.l.data(), z.r.data(), z.l.size() * sizeof(float)), 0);
}

// Review Focus 2.
TEST(Fx2, ChangingVoicesOrStagesDoesNotClick) {
  const auto x = both(sine(200, 1.0, kRate / 2));  // whole periods: runs join up
  for (const int t : {int(kChorus), int(kPhaser)})
    for (int from = 0; from <= 5; ++from)
      for (int to = 0; to <= 5; ++to) {
        const float steps = t == kChorus ? 3.f : 5.f;
        if (from == to || from > steps || to > steps) continue;
        auto e = fx(t);
        if (t == kPhaser && (from + to) % 2) e->setParam(4, 1.f);  // odd pairs: full feedback
        set(*e, {{3, float(from) / steps}});
        auto y = run(*e, x);
        e->setParam(3, float(to) / steps);
        const auto z = run(*e, x);
        y.l.insert(y.l.end(), z.l.begin(), z.l.end());
        y.r.insert(y.r.end(), z.r.begin(), z.r.end());
        EXPECT_LT(db(click(y.l, x.l.size() - 4)), -40.0) << t << ": " << from << " -> " << to;
        EXPECT_LT(db(click(y.r, x.l.size() - 4)), -40.0) << t << ": " << from << " -> " << to;
      }
}

// ---- Saturation ----

TEST(Fx2, SaturationHarmonicsByType) {
  const size_t a = kRate / 2, b = kRate;
  const auto x = both(sine(1000, 0.5, kRate));
  for (int type = 0; type < 4; ++type) {
    double prev = -200;
    for (const float drive : {0.f, 0.25f, 0.5f}) {
      auto e = fx(kSat);
      set(*e, {{0, drive}, {1, float(type) / 3.f}, {3, 0.5f}});
      const auto y = run(*e, x);
      const double h1 = mag(y.l, 1000, a, b), h2 = mag(y.l, 2000, a, b), h3 = mag(y.l, 3000, a, b);
      EXPECT_GE(db(h3 / h1), prev - 0.01) << type << " drive " << drive;
      prev = db(h3 / h1);
      if (type == 1)
        EXPECT_GT(db(h2 / h1), -40) << drive;  // tube: even harmonics
      else
        EXPECT_LT(db(h2 / h1), -90) << type;
    }
    EXPECT_GT(prev, -20) << type;
  }
}

TEST(Fx2, SaturationAliasesLessThanTheSameShaperAtBaseRate) {
  const auto x = sine(7000, 0.5, kRate);
  std::vector<float> naive(x);
  for (auto& s : naive) s = std::clamp(s * 15.848932f, -1.f, 1.f);  // 24 dB
  auto e = fx(kSat);
  set(*e, {{0, 24.f / 36.f}, {1, 1.f}, {3, 0.5f}});
  const auto y = run(*e, both(x));
  const size_t a = kRate / 2, b = kRate;
  // 5th (35 kHz) folds to 13 kHz and 7th (49 kHz) to 1 kHz at the base rate.
  for (const double hz : {13000.0, 1000.0}) {
    EXPECT_GT(db(mag(naive, hz, a, b)), -25) << hz;
    EXPECT_LT(db(mag(y.l, hz, a, b)), db(mag(naive, hz, a, b)) - 30) << hz;
  }
  EXPECT_NEAR(db(mag(y.l, 7000, a, b)), db(mag(naive, 7000, a, b)), 0.5);
}

TEST(Fx2, SaturationNeutralIsTransparentAndToneTilts) {
  for (const double hz : {50.0, 1000.0, 10000.0, 20000.0}) {
    const auto x = both(sine(hz, 0.5, kRate));
    auto e = fx(kSat);
    set(*e, {{0, 0.f}, {1, 1.f}, {2, 0.5f}, {3, 0.5f}});  // hard clip below its threshold
    const auto y = run(*e, x);
    EXPECT_NEAR(db(mag(y.l, hz, kRate / 2, kRate) / 0.5), 0.0, 0.1) << hz;
  }
  for (const float tone : {0.f, 1.f}) {
    const double s = tone > 0.5f ? 1 : -1;
    auto e = fx(kSat);
    set(*e, {{0, 0.f}, {1, 1.f}, {2, tone}, {3, 0.5f}});
    const auto lo = run(*e, both(sine(50, 0.2, kRate)));
    e->reset();
    const auto hi = run(*e, both(sine(10000, 0.2, kRate)));
    EXPECT_NEAR(db(mag(lo.l, 50, kRate / 2, kRate) / 0.2), -6 * s, 0.4);
    EXPECT_NEAR(db(mag(hi.l, 10000, kRate / 2, kRate) / 0.2), 6 * s, 0.4);
    e->reset();
    const auto mid = run(*e, both(sine(1000, 0.2, kRate)));
    EXPECT_NEAR(db(mag(mid.l, 1000, kRate / 2, kRate) / 0.2), 0, 0.1);
  }
}

// Review Focus 4.
TEST(Fx2, SaturationHasNoDcAfterOneSecond) {
  for (int type = 0; type < 4; ++type)
    for (const float drive : {0.3f, 1.f}) {
      auto e = fx(kSat);
      set(*e, {{0, drive}, {1, float(type) / 3.f}, {3, 0.5f}});
      auto x = both(sine(100, 0.8, kRate * 2));
      for (auto* c : {&x.l, &x.r})  // asymmetrical input as well
        for (auto& s : *c) s = s > 0 ? s : s * 0.3f;
      for (const auto& in : {both(sine(100, 0.8, kRate * 2)), x}) {
        e->reset();
        const auto y = run(*e, in);
        EXPECT_LT(std::fabs(mean(y.l, kRate, kRate * 2)), 1e-4) << type << " " << drive;
      }
    }
}

// ---- Bitcrusher ----

TEST(Fx2, BitcrusherLevels) {
  std::vector<float> ramp(kRate);
  for (int i = 0; i < kRate; ++i) ramp[i] = -1.f + 2.f * float(i) / float(kRate - 1);
  for (const int bits : {1, 2, 4, 8}) {
    auto e = fx(kCrush);
    set(*e, {{0, float(bits - 1) / 15.f}, {1, 0.f}});
    const auto y = run(*e, both(ramp));
    const std::set<float> levels(y.l.begin(), y.l.end());
    EXPECT_EQ(int(levels.size()), (1 << bits) + 1) << bits;
    const double step = 1.0 / (1 << (bits - 1));
    for (int i = 0; i < kRate; i += 7) ASSERT_LE(std::fabs(double(y.l[i]) - ramp[i]), step / 2 + 1e-6);
  }
}

TEST(Fx2, BitcrusherNeutralIsNearTransparent) {
  auto e = fx(kCrush);
  set(*e, {{0, 1.f}, {1, 0.f}});
  const auto x = noise(kRate);
  const auto y = run(*e, x);
  for (int i = 0; i < kRate; ++i) ASSERT_LE(std::fabs(y.l[i] - x.l[i]), 0.5f / 32768.f + 1e-7f);
}

TEST(Fx2, BitcrusherRateReductionHolds) {
  for (const float factor : {1.f, 2.f, 10.f, 50.f}) {
    auto e = fx(kCrush);
    set(*e, {{0, 1.f}, {1, logv(factor, 1, 50)}});
    const auto y = run(*e, noise(kRate));
    int changes = 1;
    for (int i = 1; i < kRate; ++i) changes += y.l[i] != y.l[i - 1];
    EXPECT_NEAR(double(kRate) / changes, factor, factor * 0.01);
  }
}

// Review Focus 3.
TEST(Fx2, BitcrusherOddBlocksIdentical) {
  const auto x = noise(kRate);
  for (const float v : {0.1f, 0.33f, 0.77f, 1.f})
    for (const float dither : {0.f, 1.f}) {
      auto a = fx(kCrush), b = fx(kCrush), c = fx(kCrush);
      for (auto* e : {a.get(), b.get(), c.get()}) set(*e, {{1, v}, {2, dither}});
      const auto y = run(*a, x);
      EXPECT_TRUE(run(*b, x, {1, 3, 17, 129, 511}) == y);
      EXPECT_TRUE(run(*c, x, {441}) == y);
    }
}

TEST(Fx2, BitcrusherDitherLinearisesLowLevels) {
  // A sine of 0.3 LSB at 4 bits vanishes without dither and survives with it.
  const auto x = both(sine(1000, 0.3 / 8, kRate * 2));
  auto e = fx(kCrush);
  set(*e, {{0, 3.f / 15.f}, {1, 0.f}, {2, 0.f}});
  EXPECT_EQ(peak(run(*e, x).l, 0, kRate), 0.0);
  set(*e, {{2, 1.f}});
  const auto y = run(*e, x);
  EXPECT_NEAR(mag(y.l, 1000, 0, y.l.size()) / (0.3 / 8), 1.0, 0.1);
  EXPECT_NE(std::memcmp(y.l.data(), y.r.data(), y.l.size() * sizeof(float)), 0);  // independent per channel
}

TEST(Fx2, BitcrusherDitherFallsSilentWithItsInput) {
  for (const int bits : {1, 8}) {
    // A tone, then an inaudible tail that never reaches zero.
    auto x = both(sine(100, 0.5, kRate));
    const auto tail = sine(100, 2e-5, kRate);
    for (auto* c : {&x.l, &x.r}) std::copy(tail.begin() + kRate / 2, tail.end(), c->begin() + kRate / 2);
    auto e = fx(kCrush);
    set(*e, {{0, (bits - 1) / 15.f}, {1, 0.f}, {2, 1.f}});
    const auto y = run(*e, x);
    const float step = 1.f / static_cast<float>(1 << (bits - 1));
    const auto loudest = [&](int from, int to) {
      float pk = 0;
      for (int f = from; f < to; ++f) pk = std::max(pk, std::fabs(y.l[f]));
      return pk;
    };
    EXPECT_EQ(loudest(kRate / 2 + kRate / 10, kRate), 0.f) << bits;
    // It fades out: the last milliseconds are far below a whole step.
    int last = kRate - 1;
    while (last > 0 && y.l[last] == 0.f) --last;
    EXPECT_LT(loudest(last - kRate / 1000, last + 1), 0.15f * step) << bits;
    EXPECT_GE(loudest(kRate / 2, kRate / 2 + kRate / 50), step) << bits;  // not cut at once
  }
}

TEST(Fx2, BitcrusherDitherOfAudibleSoundIsUntouched) {
  // Also around the zero crossings of a deep, quiet tone (-80 dBFS, 20 Hz).
  for (const double amp : {0.5, 1e-4}) {
    const auto x = both(sine(20, amp, kRate));
    auto e = fx(kCrush);
    set(*e, {{0, 7.f / 15.f}, {1, 0.f}, {2, 1.f}});
    const auto y = run(*e, x);
    uint32_t seed = 0x9E3779B9u;
    const auto rnd = [&] {
      seed ^= seed << 13;
      seed ^= seed >> 17;
      seed ^= seed << 5;
      return static_cast<float>(seed >> 8) * (1.f / 16777216.f);
    };
    for (int f = 0; f < kRate; ++f)
      for (const auto* c : {&x.l, &x.r}) {
        const float a = rnd(), noise = a - rnd(), v = (*c)[f];
        const float want = v == 0.f ? 0.f : std::clamp(std::round(v * 128.f + noise), -128.f, 128.f) / 128.f;
        if (f < kRate / 20) continue;  // the quiet tone first has to become audible
        ASSERT_EQ((c == &x.l ? y.l : y.r)[f], want) << amp << " " << f;
      }
  }
}

TEST(Fx2, BitcrusherOutputGain) {
  auto e = fx(kCrush);
  set(*e, {{0, 1.f}, {1, 0.f}, {3, 0.75f}});  // +12 dB
  const auto y = run(*e, both(std::vector<float>(100, 0.125f)));
  EXPECT_NEAR(y.l[50], 0.125 * std::pow(10.0, 0.6), 1e-5);
}

// ---- Utility ----

TEST(Fx2, UtilityDefaultsAreBitTransparent) {
  auto x = noise(5000, 3.f);
  x.l[7] = -0.f;
  x.r[7] = 1e-30f;
  auto e = fx(kUtil);
  EXPECT_TRUE(run(*e, x) == x);
  // Also after every control was moved and put back.
  for (int k = 0; k < 7; ++k) e->setParam(k, 1.f);
  run(*e, noise(kRate));
  for (int k = 0; k < 7; ++k) e->setParam(k, k < 3 ? 0.5f : 0.f);
  run(*e, noise(kRate));
  EXPECT_TRUE(run(*e, x) == x);
}

TEST(Fx2, UtilityMatrix) {
  const float L = 0.6f, R = -0.2f, M = 0.2f, S = 0.4f;
  struct Case {
    std::initializer_list<std::pair<int, float>> p;
    float l, r;
  };
  const float g = std::pow(10.f, 24.f / 20.f);
  const Case cases[] = {
      {{{0, 1.f}}, L * g, R * g},
      {{{0, 0.f}}, L / g, R / g},
      {{{1, 0.f}}, L, 0.f},
      {{{1, 1.f}}, 0.f, R},
      {{{1, 0.75f}}, L * 0.5f, R},
      {{{2, 0.f}}, M, M},
      {{{2, 1.f}}, M + 2 * S, M - 2 * S},
      {{{3, 1.f}}, M, M},
      {{{4, 1.f}}, -L, R},
      {{{5, 1.f}}, L, -R},
      {{{6, 1.f}}, R, L},
      // Order: swap, width, invert, mono, pan, gain.
      {{{6, 1.f}, {4, 1.f}}, -R, L},                 // swap before invert
      {{{6, 1.f}, {1, 1.f}}, 0.f, L},                // swap before pan
      {{{4, 1.f}, {3, 1.f}}, (R - L) / 2, (R - L) / 2},  // invert before mono
      {{{2, 0.f}, {4, 1.f}}, -M, M},                 // width before invert
      {{{3, 1.f}, {1, 1.f}}, 0.f, M},                // mono before pan
  };
  int i = 0;
  for (const auto& c : cases) {
    auto e = fx(kUtil);
    set(*e, c.p);
    const auto y = run(*e, {std::vector<float>(64, L), std::vector<float>(64, R)});
    EXPECT_NEAR(y.l[63], c.l, 1e-5) << i;
    EXPECT_NEAR(y.r[63], c.r, 1e-5) << i;
    ++i;
  }
}

// Review Focus 5.
TEST(Fx2, UtilityWidthZeroInvertLMonoIsSilence) {
  auto e = fx(kUtil);
  set(*e, {{2, 0.f}, {3, 1.f}, {4, 1.f}});
  auto y = run(*e, noise(5000));
  EXPECT_EQ(peak(y.l, 0, 5000) + peak(y.r, 0, 5000), 0.0);
  // Switched on while playing: exact silence once the ramps end.
  auto d = fx(kUtil);
  run(*d, noise(5000));
  for (const auto& [k, v] : {std::pair{2, 0.f}, {3, 1.f}, {4, 1.f}}) d->setParam(k, v);
  y = run(*d, noise(kRate));
  EXPECT_EQ(peak(y.l, kRate / 2, kRate) + peak(y.r, kRate / 2, kRate), 0.0);
}
