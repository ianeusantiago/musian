// Plan 25: parametric EQ (7), multiband compressor (8), gate (9), transient
// shaper (10).
#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <complex>
#include <memory>
#include <random>
#include <stdexcept>
#include <vector>

#include "core/automation.h"
#include "core/mixer.h"
#include "engine.h"
#include "fx/effect.h"
#include "fx/fx_factory.h"

namespace {

using musian::Effect;
constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;
constexpr int kRates[] = {44100, 48000, 96000};

enum { kEq = 7, kMulti = 8, kGate = 9, kTrans = 10 };
enum { kOff = 0, kLp, kHp, kBp, kNotch, kLowShelf, kHighShelf, kBell };

using Buf = std::vector<float>;

std::unique_ptr<Effect> fx(int type, int rate = kRate) {
  auto e = musian::makeEffect(type, rate);
  if (!e) throw std::runtime_error("effect type not available");
  return e;
}

double db(double x) { return 20 * std::log10(std::max(x, 1e-30)); }
double amp(double d) { return std::pow(10.0, d / 20); }
float expoTo01(double v, double lo, double hi) { return static_cast<float>(std::log(v / lo) / std::log(hi / lo)); }
float linTo01(double v, double lo, double hi) { return static_cast<float>((v - lo) / (hi - lo)); }
float freq01(double hz) { return expoTo01(hz, 20, 20000); }

void run2(Effect& e, Buf& l, Buf& r, int block = 512) {
  for (size_t f = 0; f < l.size(); f += static_cast<size_t>(block)) {
    const int n = static_cast<int>(std::min(static_cast<size_t>(block), l.size() - f));
    e.process(l.data() + f, r.data() + f, n);
  }
}
Buf run(Effect& e, const Buf& x, int block = 512) {
  Buf l = x, r = x;
  run2(e, l, r, block);
  EXPECT_EQ(l, r);  // same signal in both channels, same result
  return l;
}
Buf sine(double hz, double a, int frames, int rate = kRate) {
  Buf v(static_cast<size_t>(frames));
  for (int i = 0; i < frames; ++i) v[static_cast<size_t>(i)] = static_cast<float>(a * std::sin(2 * kPi * hz * i / rate));
  return v;
}
Buf noise(int frames, float a, unsigned seed = 1) {
  std::mt19937 rng(seed);
  std::uniform_real_distribution<float> u(-a, a);
  Buf v(static_cast<size_t>(frames));
  for (auto& s : v) s = u(rng);
  return v;
}
double peak(const Buf& v, size_t from, size_t to) {
  double p = 0;
  for (size_t i = from; i < to; ++i) p = std::max(p, std::fabs(double(v[i])));
  return p;
}
bool finite(const Buf& v) {
  return std::all_of(v.begin(), v.end(), [](float s) { return std::isfinite(s); });
}
// Response of an impulse response at hz.
double magAt(const Buf& ir, double hz, int rate) {
  const std::complex<double> step = std::polar(1.0, -2 * kPi * hz / rate);
  std::complex<double> z = 1, s = 0;
  for (float v : ir) {
    s += double(v) * z;
    z *= step;
  }
  return std::abs(s);
}
// Amplitude of the hz component over [from, to) (whole periods).
double tone(const Buf& v, double hz, size_t from, size_t to) {
  double re = 0, im = 0;
  for (size_t i = from; i < to; ++i) {
    re += v[i] * std::cos(2 * kPi * hz * double(i) / kRate);
    im += v[i] * std::sin(2 * kPi * hz * double(i) / kRate);
  }
  return 2 * std::hypot(re, im) / double(to - from);
}

void setBand(Effect& e, int b, int type, double hz, double gainDb, double q) {
  e.setParam(b * 4 + 0, static_cast<float>(type) / 7.f);
  e.setParam(b * 4 + 1, freq01(hz));
  e.setParam(b * 4 + 2, linTo01(gainDb, -18, 18));
  e.setParam(b * 4 + 3, expoTo01(q, 0.1, 18));
}

// Reference: Audio EQ Cookbook (RBJ) biquads evaluated on the unit circle.
double cookbook(int type, double hz, double gainDb, double q, double at, int rate) {
  const double A = std::pow(10.0, gainDb / 40), w = 2 * kPi * hz / rate, c = std::cos(w);
  const double al = std::sin(w) / (2 * q), sa = 2 * std::sqrt(A) * al;
  double b0 = 1, b1 = 0, b2 = 0, a0 = 1 + al, a1 = -2 * c, a2 = 1 - al;
  switch (type) {
    case kLp: b0 = b2 = (1 - c) / 2; b1 = 1 - c; break;
    case kHp: b0 = b2 = (1 + c) / 2; b1 = -(1 + c); break;
    case kBp: b0 = al; b1 = 0; b2 = -al; break;
    case kNotch: b0 = b2 = 1; b1 = -2 * c; break;
    case kBell:
      b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A;
      a0 = 1 + al / A; a2 = 1 - al / A;
      break;
    case kLowShelf:
      b0 = A * ((A + 1) - (A - 1) * c + sa); b1 = 2 * A * ((A - 1) - (A + 1) * c);
      b2 = A * ((A + 1) - (A - 1) * c - sa);
      a0 = (A + 1) + (A - 1) * c + sa; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - sa;
      break;
    case kHighShelf:
      b0 = A * ((A + 1) + (A - 1) * c + sa); b1 = -2 * A * ((A - 1) + (A + 1) * c);
      b2 = A * ((A + 1) + (A - 1) * c - sa);
      a0 = (A + 1) - (A - 1) * c + sa; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - sa;
      break;
    default: return 1;
  }
  const std::complex<double> z = std::polar(1.0, -2 * kPi * at / rate);
  return std::abs((b0 + b1 * z + b2 * z * z) / (a0 + a1 * z + a2 * z * z));
}

Buf impulseResponse(Effect& e, int frames) {
  Buf x(static_cast<size_t>(frames), 0.f);
  x[0] = 0.5f;
  e.reset();
  Buf y = run(e, x);
  for (float& v : y) v *= 2.f;
  return y;
}
const double kProbe[] = {30, 60, 120, 250, 480, 900, 1000, 1100, 2000, 4000, 7500, 12000, 18000, 21000};

// Largest |second difference|: a click shows as a spike against smooth audio.
double maxCurve(const Buf& v, size_t from, size_t to) {
  double m = 0;
  for (size_t i = std::max<size_t>(from, 2); i < to; ++i)
    m = std::max(m, std::fabs(double(v[i]) - 2 * double(v[i - 1]) + v[i - 2]));
  return m;
}

}  // namespace

// ---- Factory ----

TEST(FxPart1, FactoryTypesAndCounts) {
  EXPECT_EQ(musian::fxParamCount(kEq), 29);
  EXPECT_EQ(musian::fxParamCount(kMulti), 14);
  EXPECT_EQ(musian::fxParamCount(kGate), 6);
  EXPECT_EQ(musian::fxParamCount(kTrans), 3);
  EXPECT_GE(Effect::kMaxParams, 32);
  for (int t = kEq; t <= kTrans; ++t) {
    auto e = fx(t);
    EXPECT_EQ(e->type(), t);
    EXPECT_EQ(e->paramCount(), musian::fxParamCount(t));
  }
  for (int t = 11; t <= 17; ++t) {  // 11..16 reserved
    EXPECT_EQ(musian::fxParamCount(t), -1) << t;
    EXPECT_EQ(musian::makeEffect(t, kRate), nullptr) << t;
  }
}

// ---- Parametric EQ ----

TEST(ParamEq, MatchesTheCookbookResponsePerType) {
  struct Case { double hz, gain, q; };
  const Case cases[] = {{1000, 12, 0.7071}, {1000, -12, 2}, {120, 18, 6}, {6000, -18, 0.3}, {15000, 9, 1}};
  for (int rate : kRates) {
    for (int type = kLp; type <= kBell; ++type) {
      for (const Case& c : cases) {
        auto e = fx(kEq, rate);
        setBand(*e, 3, type, c.hz, c.gain, c.q);
        const Buf ir = impulseResponse(*e, rate / 2);
        for (double at : kProbe) {
          // Shelves stop at Q 2 whatever the knob says.
          const double q = type == kLowShelf || type == kHighShelf ? std::min(c.q, 2.0) : c.q;
          const double want = db(cookbook(type, c.hz, c.gain, q, at, rate));
          if (want < -60) continue;
          EXPECT_NEAR(db(magAt(ir, at, rate)), want, 0.2)
              << "type " << type << " f " << c.hz << " g " << c.gain << " q " << c.q << " at " << at << " sr " << rate;
        }
      }
    }
  }
}

TEST(ParamEq, BandsAddUpAndOutputGain) {
  auto e = fx(kEq);
  setBand(*e, 0, kLowShelf, 100, 6, 0.7071);
  setBand(*e, 6, kBell, 3000, -9, 3);
  e->setParam(28, linTo01(-6, -18, 18));
  const Buf ir = impulseResponse(*e, kRate);
  for (double at : kProbe)
    EXPECT_NEAR(db(magAt(ir, at, kRate)),
                db(cookbook(kLowShelf, 100, 6, 0.7071, at, kRate) * cookbook(kBell, 3000, -9, 3, at, kRate)) - 6, 0.2);
}

TEST(ParamEq, NeutralIsBitTransparent) {
  const Buf x = noise(kRate, 1.f);
  auto e = fx(kEq);
  EXPECT_EQ(run(*e, x), x);  // defaults
  for (int b = 0; b < 7; ++b) setBand(*e, b, b % 2 ? kOff : kBell, 500 + 700 * b, 0, 10);
  e->reset();
  EXPECT_EQ(run(*e, x), x);
  setBand(*e, 2, kBell, 500, 12, 1);  // and again after a boost went back to 0 dB
  run(*e, x);
  setBand(*e, 2, kBell, 500, 0, 1);
  run(*e, x);
  EXPECT_EQ(run(*e, x), x);
}

TEST(ParamEq, ShelfAtMaxQDoesNotRingUp) {
  for (int type : {kLowShelf, kHighShelf}) {
    auto e = fx(kEq);
    setBand(*e, 3, type, 1000, 18, 18);
    const Buf ir = impulseResponse(*e, kRate / 2);
    double top = -100;
    for (double at = 100; at < 10000; at *= 1.01) top = std::max(top, db(magAt(ir, at, kRate)));
    EXPECT_LT(top, 24) << type;
  }
}

TEST(FxPart1, OutputKnobBackAtZeroDbIsBitTransparentAgain) {
  for (int rate : kRates) {
    for (const auto& [type, param] : {std::pair{kEq, 28}, std::pair{kTrans, 2}}) {
      for (float from : {0.f, 1.f}) {
        auto e = fx(type, rate);
        const Buf x = noise(rate / 2, 1.f);
        e->setParam(param, from);
        run(*e, x);
        e->setParam(param, 0.5f);
        run(*e, x);
        EXPECT_TRUE(run(*e, x) == x) << "type " << type << " from " << from << " sr " << rate;
      }
    }
  }
}

TEST(ParamEq, SweepAtMaxQAndGainHasNoClicksOrBlowUp) {
  for (int rate : kRates) {
    auto e = fx(kEq, rate);
    setBand(*e, 3, kBell, 20, 18, 18);
    e->reset();
    Buf l = sine(200, 0.1, rate * 2, rate), r = l;
    const int tick = 64;
    // Up and down 20 Hz..20 kHz, 0.5 s each way, one automation write per tick.
    for (int f = 0; f < rate * 2; f += tick) {
      const double ph = std::fmod(double(f) / rate, 1.0);
      const int n = std::min(tick, rate * 2 - f);
      e->setParamAutomated(3 * 4 + 1, static_cast<float>(ph < 0.5 ? 2 * ph : 2 - 2 * ph), n);
      e->process(l.data() + f, r.data() + f, n);
    }
    ASSERT_TRUE(finite(l));
    EXPECT_LE(peak(l, 0, l.size()), 0.1 * amp(18) * 1.1) << rate;
    const double w = 2 * kPi * 200 / rate;
    EXPECT_LE(maxCurve(l, 0, l.size()), 0.1 * amp(18) * w * w * 3) << rate;
  }
}

TEST(ParamEq, ParameterStepsAndTypeChangesDoNotClick) {
  auto e = fx(kEq);
  setBand(*e, 3, kBell, 1000, 18, 1);
  e->reset();
  const Buf x = sine(100, 0.25, kRate / 2);
  run(*e, x);
  const double w = 2 * kPi * 100 / kRate;
  for (int type : {kLp, kLowShelf, kOff, kHp, kNotch, kHighShelf, kBp, kBell}) {
    setBand(*e, 3, type, 1000, type % 2 ? 18 : -18, 1);
    const Buf y = run(*e, x);
    double d = 0;
    for (size_t i = 1; i < y.size(); ++i) d = std::max(d, std::fabs(double(y[i]) - y[i - 1]));
    EXPECT_LE(d, 0.25 * amp(18) * w * 1.5) << type;
  }
}

TEST(ParamEq, StableNearNyquistAndAtExtremes) {
  for (int rate : kRates) {
    for (int type = kLp; type <= kBell; ++type) {
      for (float f01 : {0.f, 1.f}) {
        if (f01 == 0.f && rate != kRate) continue;  // 20 Hz rings for seconds: one rate is enough
        for (float g01 : {0.f, 1.f}) {
          auto e = fx(kEq, rate);
          e->setParam(12, static_cast<float>(type) / 7.f);
          e->setParam(13, f01);
          e->setParam(14, g01);
          e->setParam(15, 1.f);  // Q 18
          e->reset();
          const Buf y = run(*e, noise(rate / 2, 1.f));
          ASSERT_TRUE(finite(y)) << type;
          EXPECT_LT(peak(y, 0, y.size()), 200.0) << type;
          const Buf z = run(*e, Buf(static_cast<size_t>(f01 == 0.f ? rate * 6 : rate / 4), 0.f));
          EXPECT_LT(peak(z, z.size() - 100, z.size()), 1e-3) << type;  // rings out
        }
      }
    }
  }
}

TEST(ParamEq, LastParameterIsAutomatable) {
  auto e = fx(kEq);
  Buf l(4800, 0.25f), r = l;
  e->setParamAutomated(28, 1.f, 480);
  e->process(l.data(), r.data(), 4800);
  EXPECT_LT(l[100], 0.25 * amp(18) * 0.5);  // ramp, no jump
  EXPECT_NEAR(l[479], 0.25 * amp(18), 1e-3);
  EXPECT_NEAR(l[4799], 0.25 * amp(18), 1e-3);
}

TEST(ParamEq, AutomationClipDrivesParam28) {
  musian::Engine e{kRate, nullptr};
  ASSERT_EQ(e.fxSet(1, 0, kEq), 0);
  EXPECT_EQ(e.fxParam(1, 0, 28, 0.5f), 0);
  EXPECT_EQ(e.fxParam(1, 0, 29, 0.5f), -1);
  EXPECT_EQ(e.automationCreate({musian::kAutoFxParam, 1, 0, 29}), -1);
  const int id = e.automationCreate({musian::kAutoFxParam, 1, 0, 28});
  ASSERT_GT(id, 0);
  const float t[] = {0.f}, v[] = {0.75f}, tens[] = {0.f};
  const int types[] = {musian::kCurveHold};
  ASSERT_EQ(e.automationSetPoints(id, t, v, tens, types, 1), 0);
  const int track = e.addTrack();
  ASSERT_GT(e.addAutomationClip(track, id, 0, 96000, 0), 0);
  e.setSongMode(true);
  e.play();
  Buf out(9600 * 2);
  e.renderOffline(out.data(), 9600);
  EXPECT_NEAR(e.fxSmoothedForTest(1, 0, 28), amp(9), 1e-3);
}

// ---- Multiband compressor ----

namespace {
void multiNeutral(Effect& e) {
  for (int b = 0; b < 3; ++b) {
    e.setParam(3 + b * 3, 0.f);   // 1:1
    e.setParam(4 + b * 3, 0.5f);  // 0 dB
  }
}
}  // namespace

TEST(Multiband, FlatSumWithRatioOne) {
  struct X { double lo, hi; };
  for (int rate : kRates) {
    for (const X& c : {X{200, 2000}, X{80, 12000}, X{900, 1100}, X{1000, 1000}, X{4000, 300}, X{20, 20000}}) {
      auto e = fx(kMulti, rate);
      multiNeutral(*e);
      e->setParam(0, freq01(c.lo));
      e->setParam(1, freq01(c.hi));
      const Buf ir = impulseResponse(*e, rate);
      for (double at = 25; at < 20000; at *= 1.12)
        EXPECT_NEAR(db(magAt(ir, at, rate)), 0, 0.1) << c.lo << "/" << c.hi << " at " << at << " sr " << rate;
    }
  }
}

TEST(Multiband, CrossoversAreLinkwitzRiley24) {
  // Different gain per band against the analytic sum of LR4 bands.
  const double gain[3] = {amp(12), amp(-6), amp(3)};
  auto e = fx(kMulti);
  multiNeutral(*e);
  for (int b = 0; b < 3; ++b) e->setParam(4 + b * 3, linTo01(db(gain[b]), -18, 18));
  const Buf ir = impulseResponse(*e, kRate);
  auto warp = [](double hz) { return std::tan(kPi * hz / kRate); };
  for (double at = 25; at < 20000; at *= 1.3) {
    const std::complex<double> s1(0, warp(at) / warp(200)), s2(0, warp(at) / warp(2000));
    auto den = [](std::complex<double> s) { return s * s + std::sqrt(2.0) * s + 1.0; };
    const auto d1 = den(s1) * den(s1), d2 = den(s2) * den(s2);
    const auto lp1 = 1.0 / d1, hp1 = s1 * s1 * s1 * s1 / d1, lp2 = 1.0 / d2, hp2 = s2 * s2 * s2 * s2 / d2;
    const auto want = gain[0] * lp1 * (lp2 + hp2) + hp1 * (gain[1] * lp2 + gain[2] * hp2);
    EXPECT_NEAR(db(magAt(ir, at, kRate)), db(std::abs(want)), 0.05) << at;
  }
}

TEST(Multiband, CrossoversAutomatedPastEachOtherStayFlat) {
  auto e = fx(kMulti);
  multiNeutral(*e);
  const float lo = freq01(200), hi = freq01(2000);
  Buf l = sine(600, 0.5, kRate * 2), r = l;
  const int tick = 64;
  for (int f = 0; f < kRate * 2; f += tick) {
    const float t = std::min(1.f, static_cast<float>(f) / static_cast<float>(kRate));
    e->setParamAutomated(0, lo + (hi - lo) * t, tick);
    e->setParamAutomated(1, hi + (lo - hi) * t, tick);
    e->process(l.data() + f, r.data() + f, tick);
  }
  ASSERT_TRUE(finite(l));
  // Peak of each 20 ms window (12 periods) stays at the input level.
  for (size_t f = 4800; f + 960 <= l.size(); f += 960)
    EXPECT_NEAR(db(peak(l, f, f + 960) / 0.5), 0, 0.15) << f;
  const double w = 2 * kPi * 600 / kRate;
  EXPECT_LE(maxCurve(l, 4800, l.size()), 0.5 * w * w * 1.2);
}

TEST(Multiband, EachBandCompressesOnItsOwn) {
  const double hz[3] = {50, 640, 10000};
  for (int b = 0; b < 3; ++b) {
    auto e = fx(kMulti);
    multiNeutral(*e);
    e->setParam(2 + b * 3, linTo01(-30, -60, 0));
    e->setParam(3 + b * 3, linTo01(4, 1, 20));
    e->setParam(11, expoTo01(1, 0.1, 100));
    e->reset();
    Buf x(static_cast<size_t>(kRate));
    for (double h : hz) {
      const Buf s = sine(h, amp(-12), kRate);
      for (size_t i = 0; i < x.size(); ++i) x[i] += s[i];
    }
    const Buf y = run(*e, x);
    for (int k = 0; k < 3; ++k) {
      const double g = db(tone(y, hz[k], kRate / 2, kRate) / amp(-12));
      // 18 dB over at 4:1 = -13.5 dB.
      EXPECT_NEAR(g, k == b ? -13.5 : 0.0, k == b ? 1.0 : 0.5) << "band " << b << " tone " << k;
    }
  }
}

TEST(Multiband, OutputNeverExceedsTheCeiling) {
  auto e = fx(kMulti);
  multiNeutral(*e);
  for (int b = 0; b < 3; ++b) e->setParam(4 + b * 3, 1.f);  // +18 dB
  e->setParam(13, linTo01(-6, -12, 0));
  e->reset();
  const Buf y = run(*e, noise(kRate, 1.f));
  EXPECT_LE(peak(y, 0, y.size()), amp(-6) + 1e-6);
  EXPECT_GT(peak(y, 0, y.size()), amp(-6.1));
}

// ---- Gate ----

namespace {
void gateSet(Effect& e, double thr, double range, double att, double hold, double rel) {
  e.setParam(0, linTo01(thr, -80, 0));
  e.setParam(1, static_cast<float>(range / 80));
  e.setParam(2, expoTo01(att, 0.1, 100));
  e.setParam(3, static_cast<float>((hold - 10) / 500));
  e.setParam(4, expoTo01(rel, 10, 1000));
  e.reset();
}
Buf dc(int frames, double a) { return Buf(static_cast<size_t>(frames), static_cast<float>(a)); }
}  // namespace

TEST(Gate, OpensAboveAndAttenuatesByRangeBelow) {
  auto e = fx(kGate);
  gateSet(*e, -30, 24, 1, 20, 50);
  const Buf loud = run(*e, sine(1000, amp(-12), kRate / 2));
  EXPECT_NEAR(db(peak(loud, kRate / 4, kRate / 2)), -12, 0.05);
  const Buf quiet = run(*e, sine(1000, amp(-40), kRate));
  EXPECT_NEAR(db(peak(quiet, kRate / 2, kRate)), -64, 0.2);
}

TEST(Gate, AttackHoldReleaseTiming) {
  auto e = fx(kGate);
  gateSet(*e, -30, 80, 10, 110, 100);
  Buf x = dc(kRate, amp(-50));  // probe far below the threshold
  for (int i = 4800; i < 24000; ++i) x[static_cast<size_t>(i)] = 0.5f;
  const Buf y = run(*e, x);
  auto g = [&](int i) { return double(y[static_cast<size_t>(i)]) / x[static_cast<size_t>(i)]; };
  EXPECT_NEAR(g(4799), 1e-4, 1e-4);             // closed at the start
  EXPECT_NEAR(g(4800 + 480), 1 - std::exp(-1.0), 0.01);  // one attack time constant
  EXPECT_NEAR(g(23999), 1, 1e-3);
  const int close = 24000 + 5280;  // 110 ms hold
  EXPECT_NEAR(g(close - 4), 1, 1e-3);
  EXPECT_NEAR(g(close + 4800), std::exp(-1.0), 0.01);    // one release time constant
}

TEST(Gate, HysteresisAndHoverDoNotChatter) {
  auto e = fx(kGate);
  gateSet(*e, -30, 80, 0.1, 10, 10);
  // Level wanders +-1.2 dB around the threshold: opens once, stays open.
  Buf x = sine(100, 1, kRate * 2);
  for (size_t i = 0; i < x.size(); ++i)
    x[i] *= static_cast<float>(amp(-30 + 1.2 * std::sin(2 * kPi * 7 * double(i) / kRate)));
  const Buf y = run(*e, x);
  for (size_t i = kRate / 2; i < y.size(); ++i) ASSERT_NEAR(y[i], x[i], 1e-4) << i;
  // 2 dB under the threshold: stays open; 4 dB under: closes.
  Buf z = run(*e, sine(100, amp(-32), kRate / 2));
  EXPECT_NEAR(db(peak(z, kRate / 4, kRate / 2)), -32, 0.1);
  z = run(*e, sine(100, amp(-34), kRate / 2));
  EXPECT_LT(db(peak(z, kRate / 4, kRate / 2)), -100);
  // Coming back between close and open levels keeps it closed.
  z = run(*e, sine(100, amp(-32), kRate / 2));
  EXPECT_LT(db(peak(z, kRate / 4, kRate / 2)), -100);
}

TEST(Gate, SidechainKeysTheGate) {
  auto e = fx(kGate);
  gateSet(*e, -30, 80, 1, 10, 10);
  e->setParam(5, 1.f);
  e->reset();
  const Buf x = sine(500, 0.5, kRate / 2);
  EXPECT_LT(peak(run(*e, x), 0, x.size()), 1e-3);  // no buffer = silence = closed
  const Buf key = dc(512, 0.5);
  e->setSidechain(key.data(), key.data());
  EXPECT_NEAR(peak(run(*e, x), kRate / 4, kRate / 2), 0.5, 1e-3);
  const Buf none = dc(512, 0);
  e->setSidechain(none.data(), none.data());
  EXPECT_LT(peak(run(*e, x), kRate / 4, kRate / 2), 1e-3);
}

TEST(Gate, MixerSidechainLinkOpensIt) {
  musian::Mixer m{kRate};
  ASSERT_EQ(m.setFx(2, 0, kGate), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 5, 1.f), 0);
  ASSERT_EQ(m.setSend(1, 2, 0.f, true), 0);
  ASSERT_EQ(m.setToMaster(1, false), 0);
  Buf out(static_cast<size_t>(musian::Mixer::kMaxBlock) * 2);
  auto level = [&](float key) {
    for (int b = 0; b < 200; ++b) {
      m.clear(240);
      std::fill_n(m.busL(1), 240, key);
      std::fill_n(m.busR(1), 240, key);
      std::fill_n(m.busL(2), 240, 0.25f);
      std::fill_n(m.busR(2), 240, 0.25f);
      m.process(240, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
    }
    return std::fabs(out[0]);
  };
  EXPECT_LT(level(0.f), 0.001f);
  EXPECT_NEAR(level(0.9f), 0.25f, 0.01f);
  EXPECT_LT(level(0.f), 0.001f);
}

// ---- Transient shaper ----

namespace {
// A drum-like hit every 0.5 s: 1 kHz, 4 ms full, then a tail with 80 ms decay.
Buf hits(double a, int frames) {
  Buf v = sine(1000, a, frames);
  for (int i = 0; i < frames; ++i) {
    const double t = double(i % (kRate / 2)) / kRate;
    v[static_cast<size_t>(i)] *= static_cast<float>(t < 0.004 ? 1 : 0.5 * std::exp(-(t - 0.004) / 0.08));
  }
  return v;
}
struct Gains { double head, tail; };
Gains shape(float attack, float sustain, double a) {
  auto e = fx(kTrans);
  e->setParam(0, attack);
  e->setParam(1, sustain);
  e->reset();
  const Buf x = hits(a, kRate * 2), y = run(*e, x);
  auto level = [&](double t0, double t1) {  // third hit
    const size_t a0 = static_cast<size_t>(kRate + t0 * kRate), a1 = static_cast<size_t>(kRate + t1 * kRate);
    double sx = 0, sy = 0;
    for (size_t i = a0; i < a1; ++i) {
      sx += double(x[i]) * x[i];
      sy += double(y[i]) * y[i];
    }
    return 10 * std::log10(sy / sx);
  };
  return {level(0, 0.004), level(0.1, 0.25)};
}
}  // namespace

TEST(Transient, AttackAndSustainBoostAndCut) {
  Gains g = shape(1.f, 0.5f, 0.5);
  EXPECT_GT(g.head, 6);
  EXPECT_NEAR(g.tail, 0, 1);
  g = shape(0.f, 0.5f, 0.5);
  EXPECT_LT(g.head, -6);
  EXPECT_NEAR(g.tail, 0, 1);
  g = shape(0.5f, 1.f, 0.5);
  EXPECT_NEAR(g.head, 0, 1);
  EXPECT_GT(g.tail, 6);
  g = shape(0.5f, 0.f, 0.5);
  EXPECT_NEAR(g.head, 0, 1);
  EXPECT_LT(g.tail, -6);
}

TEST(Transient, IndependentOfLevel) {
  for (float at : {0.f, 1.f}) {
    const Gains a = shape(at, 1.f - at, 0.9), b = shape(at, 1.f - at, 0.009);
    EXPECT_NEAR(a.head, b.head, 0.1);
    EXPECT_NEAR(a.tail, b.tail, 0.2);
  }
}

TEST(Transient, NeutralIsBitTransparentAndSteadyToneKeepsItsLevel) {
  const Buf x = noise(kRate, 1.f);
  auto e = fx(kTrans);
  EXPECT_EQ(run(*e, x), x);
  e->setParam(0, 1.f);
  e->setParam(1, 1.f);
  e->reset();
  for (double hz : {60.0, 440.0, 5000.0}) {
    const Buf y = run(*e, sine(hz, 0.25, kRate * 2));
    EXPECT_NEAR(db(peak(y, kRate, kRate * 2) / 0.25), 0, 0.3) << hz;
  }
  e->setParam(0, 0.5f);
  e->setParam(1, 0.5f);
  e->setParam(2, linTo01(-6, -18, 18));
  e->reset();
  EXPECT_NEAR(db(peak(run(*e, dc(480, 0.5)), 0, 480) / 0.5), -6, 0.01);
}

TEST(Transient, SteadyBassNotesAreNotModulated) {
  for (double hz : {41.2, 51.9, 55.0, 65.4, 110.0}) {
    for (int k : {0, 1}) {
      for (float v : {0.f, 1.f}) {
        auto e = fx(kTrans);
        e->setParam(k, v);
        e->reset();
        const Buf y = run(*e, sine(hz, 0.25, kRate * 3));
        // Fit the fundamental over whole periods of the last second; the rest is distortion.
        const size_t n = static_cast<size_t>(std::lround(std::floor(hz) / hz * kRate)), from = y.size() - n;
        double re = 0, im = 0, all = 0;
        for (size_t i = from; i < y.size(); ++i) {
          re += y[i] * std::sin(2 * kPi * hz * double(i) / kRate);
          im += y[i] * std::cos(2 * kPi * hz * double(i) / kRate);
          all += double(y[i]) * y[i];
        }
        re *= 2 / double(n);
        im *= 2 / double(n);
        const double a = std::hypot(re, im);
        double rest = 0;
        for (size_t i = from; i < y.size(); ++i) {
          const double w = 2 * kPi * hz * double(i) / kRate, d = y[i] - re * std::sin(w) - im * std::cos(w);
          rest += d * d;
        }
        EXPECT_NEAR(db(a / 0.25), 0, 0.1) << hz << " Hz, param " << k << " = " << v;
        EXPECT_LT(std::sqrt(rest / all), 0.005) << hz << " Hz, param " << k << " = " << v;
      }
    }
  }
}

// ---- All four ----

namespace {
void active(Effect& e) {
  switch (e.type()) {
    case kEq:
      for (int b = 0; b < 7; ++b) setBand(e, b, 1 + b, 60 * std::pow(2.5, b), b % 2 ? 9 : -9, 0.5 + b);
      break;
    case kMulti:
      for (int b = 0; b < 3; ++b) {
        e.setParam(2 + b * 3, 0.4f);
        e.setParam(3 + b * 3, 0.3f);
        e.setParam(4 + b * 3, 0.8f);
      }
      break;
    case kGate: gateSet(e, -20, 60, 1, 15, 20); break;
    default:
      e.setParam(0, 0.9f);
      e.setParam(1, 0.2f);
  }
  e.reset();
}
}  // namespace

TEST(FxPart1, OutputDoesNotDependOnBlockSize) {
  Buf x = noise(kRate / 2, 0.8f, 4);
  for (size_t i = 0; i < x.size(); ++i) x[i] *= (i / 3000) % 2 ? 0.02f : 1.f;
  for (int t = kEq; t <= kTrans; ++t) {
    Buf ref;
    for (int block : {512, 1, 7, 64, 4800}) {
      auto e = fx(t);
      active(*e);
      for (int k = 0; k < e->paramCount(); ++k)  // a pending step and a ramp longer than most blocks
        if (k % 3 == 1) e->setParam(k, 0.6f);
      e->setParamAutomated(0, 0.45f, 1000);
      const Buf y = run(*e, x, block);
      if (ref.empty()) ref = y;
      EXPECT_EQ(y, ref) << "type " << t << " block " << block;
    }
  }
}

TEST(FxPart1, SilenceAndFullScaleStayFiniteAtEveryRateAndExtreme) {
  for (int rate : kRates) {
    for (int t = kEq; t <= kTrans; ++t) {
      for (float v : {0.f, 1.f}) {
        auto e = fx(t, rate);
        if (t != kEq)
          for (int k = 0; k < e->paramCount(); ++k)
            if (!(t == kGate && k == 5)) e->setParam(k, v);
        e->reset();
        const Buf silent(static_cast<size_t>(rate / 4), 0.f);
        EXPECT_EQ(peak(run(*e, silent), 0, silent.size()), 0.0) << t;
        Buf sq(static_cast<size_t>(rate / 2));
        for (size_t i = 0; i < sq.size(); ++i) sq[i] = (i / 50) % 2 ? 1.f : -1.f;
        EXPECT_TRUE(finite(run(*e, sq))) << t;
        const Buf tail = run(*e, silent);
        EXPECT_TRUE(finite(tail)) << t;
      }
    }
  }
}

TEST(FxPart1, RandomAutomationOfEveryParameterStaysFinite) {
  std::mt19937 rng(11);
  std::uniform_real_distribution<float> u(0.f, 1.f);
  for (int t = kEq; t <= kTrans; ++t) {
    auto e = fx(t);
    for (int it = 0; it < 3000; ++it) {
      e->setParamAutomated(static_cast<int>(rng() % static_cast<unsigned>(e->paramCount())), u(rng), 64);
      Buf l = noise(64, 1.f, static_cast<unsigned>(it)), r = l;
      e->process(l.data(), r.data(), 64);
      ASSERT_TRUE(finite(l)) << t;
      ASSERT_LT(peak(l, 0, 64), 1e6) << t;
    }
  }
}
