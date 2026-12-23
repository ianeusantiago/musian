#include <gtest/gtest.h>

#include <atomic>
#include <cmath>
#include <functional>
#include <cstdlib>
#include <cstring>
#include <new>
#include <random>
#include <vector>

#include "core/mixer.h"
#include "fx/effect.h"
#include "fx/fx_factory.h"
#include "fx/limiter.h"

// Allocation counter for the whole test binary; counts only while armed.
namespace {
std::atomic<bool> gCount{false};
std::atomic<long> gAllocs{0};
}  // namespace

void* operator new(std::size_t n) {
  if (gCount.load(std::memory_order_relaxed)) gAllocs.fetch_add(1, std::memory_order_relaxed);
  if (void* p = std::malloc(n ? n : 1)) return p;
  throw std::bad_alloc();
}
void* operator new[](std::size_t n) { return operator new(n); }
void operator delete(void* p) noexcept { std::free(p); }
void operator delete[](void* p) noexcept { std::free(p); }
void operator delete(void* p, std::size_t) noexcept { std::free(p); }
void operator delete[](void* p, std::size_t) noexcept { std::free(p); }

namespace {

using musian::Effect;
using musian::Mixer;
constexpr int kRate = 48000;
constexpr double kPi = 3.14159265358979323846;

enum { kNone = 0, kFilter, kDelay, kReverb, kComp, kLimiter, kDist };

std::unique_ptr<Effect> fx(int type) {
  auto e = musian::makeEffect(type, kRate);
  EXPECT_NE(e, nullptr);
  return e;
}

// Processes mono-in-both-channels signal x through e in 512-frame blocks; returns L.
std::vector<float> run(Effect& e, const std::vector<float>& x, std::vector<float>* right = nullptr) {
  std::vector<float> l = x, r = x;
  for (size_t f = 0; f < x.size(); f += 512) {
    const int n = static_cast<int>(std::min<size_t>(512, x.size() - f));
    e.process(l.data() + f, r.data() + f, n);
  }
  if (right) *right = r;
  return l;
}

std::vector<float> sine(double hz, double amp, int frames) {
  std::vector<float> v(frames);
  for (int i = 0; i < frames; ++i) v[i] = static_cast<float>(amp * std::sin(2 * kPi * hz * i / kRate));
  return v;
}

double rms(const std::vector<float>& v, size_t from, size_t to) {
  double s = 0;
  for (size_t i = from; i < to; ++i) s += double(v[i]) * v[i];
  return std::sqrt(s / double(to - from));
}
double peak(const std::vector<float>& v, size_t from, size_t to) {
  double p = 0;
  for (size_t i = from; i < to; ++i) p = std::max(p, std::fabs(double(v[i])));
  return p;
}
double db(double x) { return 20 * std::log10(x); }
// Magnitude of frequency hz (Goertzel-ish DFT bin) over [from, to).
double mag(const std::vector<float>& v, double hz, size_t from, size_t to) {
  double re = 0, im = 0;
  for (size_t i = from; i < to; ++i) {
    re += v[i] * std::cos(2 * kPi * hz * i / kRate);
    im += v[i] * std::sin(2 * kPi * hz * i / kRate);
  }
  return 2 * std::sqrt(re * re + im * im) / double(to - from);
}
float lpFreq(float hz) { return static_cast<float>(std::log(hz / 20.0) / std::log(1000.0)); }

}  // namespace

TEST(Fx, ParamCounts) {
  EXPECT_EQ(musian::fxParamCount(kNone), 0);
  EXPECT_EQ(musian::fxParamCount(kFilter), 3);
  EXPECT_EQ(musian::fxParamCount(kDelay), 4);
  EXPECT_EQ(musian::fxParamCount(kReverb), 4);
  EXPECT_EQ(musian::fxParamCount(kComp), 6);  // 5 = Sidechain
  EXPECT_EQ(musian::fxParamCount(kLimiter), 2);
  EXPECT_EQ(musian::fxParamCount(kDist), 3);
  EXPECT_EQ(musian::fxParamCount(17), -1);
  EXPECT_EQ(musian::fxParamCount(-1), -1);
  EXPECT_EQ(musian::makeEffect(17, kRate), nullptr);
}

TEST(Fx, FilterLowAndHighPass) {
  auto lp = fx(kFilter);
  lp->setParam(0, 0.f);  // LP
  lp->setParam(1, lpFreq(1000.f));
  auto hi = sine(10000, 0.5, kRate / 2);
  auto lo = sine(100, 0.5, kRate / 2);
  const auto a = run(*lp, hi);
  lp->reset();
  const auto b = run(*lp, lo);
  EXPECT_LE(db(rms(a, 4800, a.size()) / rms(hi, 4800, hi.size())), -20.0);
  EXPECT_NEAR(db(rms(b, 4800, b.size()) / rms(lo, 4800, lo.size())), 0.0, 1.0);

  auto hp = fx(kFilter);
  hp->setParam(0, 0.5f);  // HP
  hp->setParam(1, lpFreq(1000.f));
  const auto c = run(*hp, lo);
  hp->reset();
  const auto d = run(*hp, hi);
  EXPECT_LE(db(rms(c, 4800, c.size()) / rms(lo, 4800, lo.size())), -20.0);
  EXPECT_NEAR(db(rms(d, 4800, d.size()) / rms(hi, 4800, hi.size())), 0.0, 1.0);
}

TEST(Fx, DelaySyncedEchoAndFeedbackDecay) {
  auto d = fx(kDelay);  // default 1/8 dotted, ping-pong on
  d->setTempo(120.0);
  d->setParam(2, 0.f);  // ping-pong off: echoes on both channels
  std::vector<float> x(kRate * 2, 0.f);
  x[0] = 1.f;
  const auto y = run(*d, x);
  const int T = 18000;  // 0.75 beat at 120 BPM
  size_t at = 1;
  for (size_t i = 1; i < size_t(T + 2000); ++i)
    if (std::fabs(y[i]) > std::fabs(y[at])) at = i;
  EXPECT_NEAR(double(at), double(T), 1.0);
  const double e1 = peak(y, T - 50, T + 50), e2 = peak(y, 2 * T - 200, 2 * T + 200);
  EXPECT_GT(e1, 0.3);
  EXPECT_LT(e2, e1);
  EXPECT_GT(e2, 0.0);
}

TEST(Fx, DelayTempoChangeResyncs) {
  auto d = fx(kDelay);
  d->setParam(2, 0.f);
  d->setTempo(60.0);  // 0.75 beat = 36000
  std::vector<float> x(kRate, 0.f);
  run(*d, x);  // settle
  d->setTempo(120.0);
  std::vector<float> s(kRate, 0.f);
  run(*d, s);  // glide
  std::vector<float> imp(kRate, 0.f);
  imp[0] = 1.f;
  const auto y = run(*d, imp);
  size_t at = 1;
  for (size_t i = 1; i < y.size(); ++i)
    if (std::fabs(y[i]) > std::fabs(y[at])) at = i;
  EXPECT_NEAR(double(at), 18000.0, 2.0);
}

TEST(Fx, ReverbTailAndStability) {
  auto r = fx(kReverb);
  std::vector<float> x(kRate * 2, 0.f);
  x[0] = 1.f;
  const auto y = run(*r, x);
  EXPECT_GT(rms(y, kRate / 2, kRate / 2 + 4800), 1e-5);
  std::mt19937 rng(1);
  std::uniform_real_distribution<float> u(-1.f, 1.f);
  std::vector<float> n(kRate * 10);
  for (auto& v : n) v = u(rng);
  std::vector<float> right;
  const auto z = run(*r, n, &right);
  for (size_t i = 0; i < z.size(); ++i) {
    ASSERT_TRUE(std::isfinite(z[i]) && std::isfinite(right[i]));
    ASSERT_LT(std::fabs(z[i]), 100.f);
  }
}

TEST(Fx, CompressorRatio4) {
  auto c = fx(kComp);  // defaults: -18 dB, 4:1, 10 ms, 120 ms, 0 dB makeup
  const double amp = std::pow(10.0, -6.0 / 20.0);
  const auto x = sine(1000, amp, kRate);
  const auto y = run(*c, x);
  EXPECT_NEAR(db(peak(y, kRate / 2, kRate)), -15.0, 1.0);
}

TEST(Fx, LimiterNeverExceedsCeiling) {
  auto l = fx(kLimiter);  // ceiling -0.3 dB
  const float ceil = static_cast<float>(std::pow(10.0, -0.3 / 20.0));
  std::mt19937 rng(7);
  std::uniform_real_distribution<float> u(0.f, 1.f);
  std::vector<float> x(kRate * 2);
  for (size_t i = 0; i < x.size(); ++i) {
    x[i] = ((i / 100) % 2) ? 1.f : -1.f;
    if (u(rng) < 0.001f) x[i] = (u(rng) < 0.5f ? -1.f : 1.f) * (2.f + 6.f * u(rng));
  }
  std::vector<float> r;
  const auto y = run(*l, x, &r);
  for (size_t i = 0; i < y.size(); ++i) {
    ASSERT_LE(std::fabs(y[i]), ceil) << i;
    ASSERT_LE(std::fabs(r[i]), ceil) << i;
  }
  EXPECT_LE(static_cast<musian::LimiterFx*>(l.get())->clampCount(), long(y.size() / 1000));
  l->setParam(0, 0.5f);  // -6 dB
  const auto y2 = run(*l, x);
  EXPECT_LE(peak(y2, 0, y2.size()), std::pow(10.0, -6.0 / 20.0) + 1e-6);
}

TEST(Fx, DistortionBoundedOddHarmonicsRiseWithDrive) {
  const auto x = sine(500, 0.5, kRate / 2);
  double h3[2];
  for (int k = 0; k < 2; ++k) {
    auto d = fx(kDist);
    d->setParam(0, k == 0 ? 0.1f : 1.f);
    d->setParam(1, 1.f);  // tone 20 kHz
    d->setParam(2, 1.f);  // 0 dB out
    const auto y = run(*d, x);
    EXPECT_LE(peak(y, 0, y.size()), 1.0 + 1e-6);
    h3[k] = mag(y, 1500, 4800, y.size()) / mag(y, 500, 4800, y.size());
  }
  EXPECT_GT(h3[1], h3[0] * 2);
}

TEST(Fx, ParamStepIsSmoothed) {
  auto d = fx(kDist);
  d->setParam(2, 0.f);  // -24 dB
  std::vector<float> x(kRate / 4, 0.5f);
  run(*d, x);
  d->setParam(2, 1.f);  // 0 dB
  const auto y = run(*d, x);
  double maxDelta = 0;
  for (size_t i = 1; i < y.size(); ++i) maxDelta = std::max(maxDelta, std::fabs(double(y[i]) - y[i - 1]));
  EXPECT_GT(y.back(), 0.3f);
  EXPECT_LT(maxDelta, 0.01);
}

// ---- Mixer slot chain ----

namespace {
struct MixRig {
  explicit MixRig(int rate = kRate) : m(rate) {}
  Mixer m;
  std::vector<float> out = std::vector<float>(Mixer::kMaxBlock * 2);
  // Feeds x into insert 1 and returns Master L.
  std::vector<float> run(const std::vector<float>& x, int block = 256) {
    std::vector<float> y(x.size());
    for (size_t f = 0; f < x.size(); f += block) {
      const int n = static_cast<int>(std::min<size_t>(block, x.size() - f));
      m.clear(n);
      std::memcpy(m.busL(1), x.data() + f, sizeof(float) * n);
      std::memcpy(m.busR(1), x.data() + f, sizeof(float) * n);
      gCount = true;
      m.process(n, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
      gCount = false;
      for (int i = 0; i < n; ++i) y[f + i] = out[i * 2];
    }
    return y;
  }
};
}  // namespace

TEST(MixerFx, BadArgs) {
  Mixer m(kRate);
  EXPECT_EQ(m.setFx(-1, 0, kFilter), -1);
  EXPECT_EQ(m.setFx(65, 0, kFilter), -1);
  EXPECT_EQ(m.setFx(1, Mixer::kSlots, kFilter), -1);
  EXPECT_EQ(m.setFx(1, 0, 17), -1);
  EXPECT_EQ(m.setFxParam(1, 0, 0, 0.5f), -1);  // empty slot
  EXPECT_EQ(m.setFx(1, 0, kFilter), 0);
  EXPECT_EQ(m.setFxParam(1, 0, 3, 0.5f), -1);
  EXPECT_EQ(m.setFxParam(1, 0, 0, 1.5f), -1);
  EXPECT_EQ(m.setFxParam(1, 0, 0, NAN), -1);
  EXPECT_EQ(m.setFxParam(1, 0, 2, 1.f), 0);
  EXPECT_EQ(m.setFxMix(1, 0, -0.1f), -1);
  EXPECT_EQ(m.setFxMix(1, 0, 1.f), 0);
  EXPECT_EQ(m.setFxEnabled(1, 10, true), -1);
  EXPECT_EQ(m.setSlotsEnabled(65, true), -1);
  EXPECT_EQ(m.moveFx(1, 0, 10), -1);
  EXPECT_EQ(m.moveFx(1, -1, 0), -1);
  EXPECT_EQ(m.moveFx(1, 0, 9), 0);
  EXPECT_EQ(m.setFx(1, 9, kNone), 0);
}

TEST(MixerFx, ChainOrderMatters) {
  const auto x = sine(3000, 0.9, kRate / 4);
  std::vector<float> y[2];
  for (int k = 0; k < 2; ++k) {
    MixRig r;
    const int fs = k == 0 ? 0 : 1, ds = k == 0 ? 1 : 0;
    r.m.setFx(1, fs, kFilter);
    r.m.setFxParam(1, fs, 1, lpFreq(500.f));
    r.m.setFx(1, ds, kDist);
    r.m.setFxParam(1, ds, 0, 1.f);
    y[k] = r.run(x);
  }
  EXPECT_GT(std::fabs(rms(y[0], 4800, y[0].size()) - rms(y[1], 4800, y[1].size())), 0.01);
}

TEST(MixerFx, DisabledSlotAndSwitchAreBitExactBypass) {
  std::mt19937 rng(3);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 2);
  for (auto& v : x) v = u(rng);
  MixRig ref;
  const auto a = ref.run(x);
  MixRig off;
  off.m.setFx(1, 0, kDist);
  off.m.setFxEnabled(1, 0, false);
  off.m.setFx(1, 1, kFilter);
  off.m.setFxParam(1, 1, 1, lpFreq(300.f));
  off.m.setFxEnabled(1, 1, false);
  const auto b = off.run(x);
  MixRig sw;
  sw.m.setFx(1, 0, kDist);
  sw.m.setSlotsEnabled(1, false);
  const auto c = sw.run(x);
  ASSERT_EQ(a.size(), b.size());
  // Disabled at load time: bypassed from the first sample.
  for (size_t i = 0; i < a.size(); ++i) {
    ASSERT_EQ(a[i], b[i]) << i;
    ASSERT_EQ(a[i], c[i]) << i;
  }
}

TEST(MixerFx, MixZeroIsDry) {
  std::mt19937 rng(5);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 4);
  for (auto& v : x) v = u(rng);
  MixRig ref;
  const auto a = ref.run(x);
  MixRig dry;
  dry.m.setFx(1, 0, kDist);
  dry.m.setFxParam(1, 0, 0, 1.f);
  dry.m.setFxMix(1, 0, 0.f);
  const auto b = dry.run(x);
  for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << i;
}

TEST(MixerFx, SwapWhileProcessingNoNaNNoAllocation) {
  MixRig r;
  r.m.setTempo(128.0);
  std::mt19937 rng(9);
  std::uniform_real_distribution<float> u(-1.f, 1.f);
  std::vector<float> x(256);
  gAllocs = 0;
  for (int it = 0; it < 600; ++it) {
    for (auto& v : x) v = u(rng);
    const int slot = it % Mixer::kSlots;
    ASSERT_EQ(r.m.setFx(1, slot, 1 + (it + it / 10) % 10), 0);
    if (it % 7 == 0) r.m.setFx(1, (slot + 3) % Mixer::kSlots, kNone);
    if (it % 11 == 0) r.m.moveFx(1, slot, (slot + 5) % Mixer::kSlots);
    if (it % 13 == 0) r.m.setFxEnabled(1, slot, it % 2 == 0);
    if (it % 17 == 0) r.m.setSlotsEnabled(1, it % 3 != 0);
    r.m.setFxParam(1, slot, 0, u(rng) * 0.5f + 0.5f);
    r.m.setFxMix(1, slot, u(rng) * 0.5f + 0.5f);
    if (it % 50 == 0) r.m.setTempo(80.0 + it % 100);
    const auto y = r.run(x);
    for (float v : y) ASSERT_TRUE(std::isfinite(v));
  }
  EXPECT_EQ(gAllocs.load(), 0);
}

TEST(MixerFx, ReenableClearsTail) {
  MixRig r;
  r.m.setFx(1, 0, kDelay);
  r.m.setTempo(120.0);
  std::vector<float> x(kRate / 4, 0.f);
  x[0] = 1.f;
  r.run(x);  // impulse into the delay line (echo at 18000 not yet played)
  r.m.setFxEnabled(1, 0, false);
  std::vector<float> z(kRate / 8, 0.f);
  r.run(z);
  r.m.setFxEnabled(1, 0, true);
  const auto y = r.run(std::vector<float>(kRate, 0.f));
  EXPECT_LT(peak(y, 0, y.size()), 1e-6);
}

// ---- Effects part 2 (ids 11..16) in the slot chain ----

TEST(MixerFx, PartTwoEffectsDoNotAllocate) {
  MixRig r;
  std::mt19937 rng(21);
  std::uniform_real_distribution<float> u(-1.f, 1.f);
  std::vector<float> x(256);
  gAllocs = 0;
  for (int it = 0; it < 600; ++it) {
    for (auto& v : x) v = u(rng);
    const int slot = it % Mixer::kSlots, type = 11 + it % 6;
    ASSERT_EQ(r.m.setFx(1, slot, type), 0);
    for (int k = 0; k < musian::fxParamCount(type); ++k) r.m.setFxParam(1, slot, k, u(rng) * 0.5f + 0.5f);
    r.m.setFxMix(1, slot, it % 5 == 0 ? 0.f : u(rng) * 0.5f + 0.5f);
    if (it % 13 == 0) r.m.setFxEnabled(1, slot, it % 2 == 0);
    if (it % 17 == 0) r.m.setSlotsEnabled(1, it % 3 != 0);
    const auto y = r.run(x);
    for (float v : y) ASSERT_TRUE(std::isfinite(v));
  }
  EXPECT_EQ(gAllocs.load(), 0);
}

TEST(MixerFx, PartialMixIsTheExactBlendOfDryAndWet) {
  // Every effect but Multiband and Saturation (their wet path shifts phase).
  std::mt19937 rng(23);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 4);
  for (auto& v : x) v = u(rng);
  for (const int type : {1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 15, 16})
    for (const float mix : {0.f, 0.3f, 1.f}) {
      auto want = run(*fx(type), x);
      if (mix != 1.f)
        for (size_t i = 0; i < x.size(); ++i) want[i] = x[i] + (want[i] - x[i]) * mix;
      MixRig ref, r;
      const auto a = ref.run(want);
      r.m.setFx(1, 0, type);
      r.m.setFxMix(1, 0, mix);
      const auto b = r.run(x);
      for (size_t i = 0; i < a.size(); ++i) ASSERT_EQ(a[i], b[i]) << type << " mix " << mix << " @" << i;
    }
}

TEST(MixerFx, SaturationMixEndsAreExact) {
  std::mt19937 rng(25);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 4);
  for (auto& v : x) v = u(rng);
  MixRig dryRef, wetRef, dry, wet, back;
  const auto a = dryRef.run(x), b = wetRef.run(run(*fx(14), x));
  dry.m.setFx(1, 0, 14);
  dry.m.setFxMix(1, 0, 0.f);
  wet.m.setFx(1, 0, 14);
  EXPECT_EQ(dry.run(x), a);
  EXPECT_EQ(wet.run(x), b);
  // Moved to 0 % while playing: exact again once the 10 ms ramp ends.
  back.m.setFx(1, 0, 14);
  back.m.setFxMix(1, 0, 0.5f);
  back.run(x);
  back.m.setFxMix(1, 0, 0.f);
  const auto c = back.run(x);
  for (size_t i = 1024; i < a.size(); ++i) ASSERT_EQ(c[i], a[i]) << i;
}

TEST(MixerFx, SaturationHalfMixIsFlat) {
  for (const int rate : {44100, 48000, 96000})
    for (const float mix : {0.1f, 0.5f}) {
      MixRig r(rate);
      r.m.setFx(1, 0, 14);
      r.m.setFxParam(1, 0, 0, 0.f);   // 0 dB drive, tape
      r.m.setFxParam(1, 0, 3, 0.5f);  // 0 dB output
      r.m.setFxMix(1, 0, mix);
      std::vector<float> x(rate, 0.f);
      x[0] = 0.01f;
      const auto y = r.run(x);
      for (double hz = 20; hz <= 18000; hz *= 1.15) {
        double re = 0, im = 0;
        for (size_t i = 0; i < y.size(); ++i) {
          re += y[i] * std::cos(2 * kPi * hz * double(i) / rate);
          im += y[i] * std::sin(2 * kPi * hz * double(i) / rate);
        }
        EXPECT_NEAR(db(std::hypot(re, im) / 0.01), 0.0, 0.5) << rate << " Hz, mix " << mix << ": " << hz;
      }
    }
}

namespace {
// Multiband with ratio 1 on every band: the wet path is a pure all-pass.
void neutralMultiband(Mixer& m, float mix) {
  m.setFx(1, 0, 8);
  for (int b = 0; b < 3; ++b) m.setFxParam(1, 0, 3 + b * 3, 0.f);
  m.setFxMix(1, 0, mix);
}
}  // namespace

TEST(MixerFx, MultibandPartialMixIsFlat) {
  for (const int rate : {44100, 48000, 96000})
    for (const float mix : {0.1f, 0.5f}) {
      MixRig r(rate);
      neutralMultiband(r.m, mix);
      std::vector<float> x(rate, 0.f);
      x[0] = 0.5f;
      const auto y = r.run(x);
      for (double hz = 20; hz <= 18000; hz *= 1.15) {
        double re = 0, im = 0;
        for (size_t i = 0; i < y.size(); ++i) {
          re += y[i] * std::cos(2 * kPi * hz * double(i) / rate);
          im += y[i] * std::sin(2 * kPi * hz * double(i) / rate);
        }
        EXPECT_NEAR(db(std::hypot(re, im) / 0.5), 0.0, 0.5) << rate << " Hz, mix " << mix << ": " << hz;
      }
    }
}

TEST(MixerFx, MultibandPartialMixIsFlatWhileACrossoverMoves) {
  const int block = 256;
  for (const double hz : {100.0, 200.0, 1000.0, 3000.0})
    for (const float mix : {0.1f, 0.5f}) {
      const auto x = sine(hz, 0.5, block * 750);  // 4 s
      MixRig r;
      neutralMultiband(r.m, mix);
      std::vector<float> y;
      for (size_t f = 0; f < x.size(); f += block) {
        // Low crossover: 200 Hz .. 2 kHz and back, once, one write per block.
        const double t = double(f) / double(x.size());
        r.m.drainFx();
        r.m.automateFxParam(1, 0, 0, static_cast<float>(0.5 - 0.1667 * std::cos(2 * kPi * t)), block);
        const auto z = r.run(std::vector<float>(x.begin() + f, x.begin() + f + block), block);
        y.insert(y.end(), z.begin(), z.end());
      }
      const size_t w = kRate / 20;  // whole periods
      double worst = 0;
      for (size_t f = w * 2; f + w <= y.size(); f += w)
        worst = std::max(worst, std::fabs(db(rms(y, f, f + w) / rms(x, f, f + w))));
      EXPECT_LT(worst, 0.5) << hz << " Hz, mix " << mix;
    }
}

TEST(MixerFx, MultibandMixEndsAreExact) {
  std::mt19937 rng(27);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 4);
  for (auto& v : x) v = u(rng);
  MixRig dryRef, wetRef, dry, wet;
  const auto a = dryRef.run(x), b = wetRef.run(run(*fx(8), x));
  dry.m.setFx(1, 0, 8);
  dry.m.setFxMix(1, 0, 0.f);
  wet.m.setFx(1, 0, 8);
  EXPECT_EQ(dry.run(x), a);
  EXPECT_EQ(wet.run(x), b);
}

// A tempo map cuts the render into blocks of at most 64 frames.
TEST(MixerFx, AlignedPartialMixIsIndependentOfTheBlockCut) {
  std::mt19937 rng(29);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  std::vector<float> x(kRate / 4);
  for (auto& v : x) v = u(rng);
  for (const int type : {8, 14}) {
    std::vector<std::vector<float>> out;
    for (const int block : {4096, 256, 64, 37}) {
      MixRig r;
      r.m.setFx(1, 0, type);
      r.m.setFxMix(1, 0, 0.5f);
      out.push_back(r.run(x, block));
    }
    for (size_t k = 1; k < out.size(); ++k) EXPECT_EQ(out[k], out[0]) << type << " cut " << k;
  }
}

TEST(MixerFx, SaturationMixEnableAndReplaceDoNotClick) {
  // 10 kHz, where raw and aligned dry are in antiphase. A sine satisfies
  // y[n] = 2 cos(w) y[n-1] - y[n-2]; a step of height h breaks that by about h.
  const double hz = 10000, k2 = 2 * std::cos(2 * kPi * hz / kRate);
  const auto x = sine(hz, 0.25, kRate / 10);  // whole periods: runs join up
  MixRig r;
  r.m.setFx(1, 0, 14);
  r.m.setFxParam(1, 0, 0, 0.f);
  r.m.setFxParam(1, 0, 1, 1.f);  // hard clip: linear at this level
  r.m.setFxParam(1, 0, 3, 0.5f);
  std::vector<float> y;
  std::vector<size_t> at;
  const auto play = [&] {
    at.push_back(y.size());
    const auto z = r.run(x);
    y.insert(y.end(), z.begin(), z.end());
  };
  play();
  for (const float mix : {0.5f, 0.f, 0.3f, 0.02f, 0.f, 1.f, 0.f, 0.5f}) {
    r.m.setFxMix(1, 0, mix);
    play();
  }
  for (const bool on : {false, true}) {
    r.m.setFxEnabled(1, 0, on);
    play();
  }
  r.m.setFx(1, 0, 16);  // Utility: its dry is not delayed
  play();
  r.m.setFx(1, 0, 14);
  play();
  r.m.setFx(1, 0, 0);
  play();
  for (size_t e = 1; e < at.size(); ++e) {
    double worst = 0;
    const size_t to = e + 1 < at.size() ? at[e + 1] : y.size();
    for (size_t i = at[e]; i < to; ++i) worst = std::max(worst, std::fabs(y[i] - k2 * y[i - 1] + y[i - 2]));
    EXPECT_LT(db(worst), -40.0) << "edit " << e;
  }
}

TEST(Fx, LimiterGainHasNoStep) {
  auto l = fx(kLimiter);
  l->setParam(0, 0.5f);  // ceiling -6 dB
  const float ceil = static_cast<float>(std::pow(10.0, -6.0 / 20.0));
  auto x = sine(100, ceil * 0.999, kRate / 2);
  const auto burst = sine(100, 1.0, kRate / 2);
  for (size_t i = 4920; i < x.size(); ++i) x[i] = burst[i];  // jumps at a crest
  const auto y = run(*l, x);
  // Applied gain = y / x delayed by the 1 ms lookahead; it must not step.
  const size_t D = kRate / 1000;
  double maxDelta = 0, prev = -1;
  for (size_t i = D; i < y.size(); ++i) {
    ASSERT_LE(std::fabs(y[i]), ceil) << i;
    if (std::fabs(x[i - D]) < 0.05f) {
      prev = -1;
      continue;
    }
    const double g = y[i] / x[i - D];
    if (prev >= 0) maxDelta = std::max(maxDelta, std::fabs(g - prev));
    prev = g;
  }
  EXPECT_LT(maxDelta, 0.05);
  EXPECT_EQ(static_cast<musian::LimiterFx*>(l.get())->clampCount(), 0);
}

TEST(MixerFx, LoadedEffectStartsAtItsParamsNotDefaults) {
  // Params set right after fx_set (project load) must apply from the first
  // sample: no 10 ms glide from the defaults (filter default = 20 kHz open).
  MixRig r;
  r.m.setFx(1, 0, kFilter);
  r.m.setFxParam(1, 0, 1, lpFreq(50.f));
  const auto y = r.run(sine(5000, 0.9, 256));
  EXPECT_LT(rms(y, 0, y.size()), 0.01);
}

// ---- Sidechain (plan 09) ----

TEST(Fx, CompressorSidechainOnWithoutBufferDetectsSilence) {
  auto c = fx(kComp);
  c->setParam(5, 1.f);
  c->reset();
  const auto x = sine(1000, 0.5, kRate / 2);
  const auto y = run(*c, x);
  EXPECT_NEAR(peak(y, kRate / 4, kRate / 2), 0.5, 0.01);  // no reduction on its own tone
}

TEST(MixerFx, CompressorDucksOnlyWhileSidechainPlays) {
  Mixer m{kRate};
  std::vector<float> out(Mixer::kMaxBlock * 2);
  ASSERT_EQ(m.setFx(2, 0, kComp), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 0, 0.5f), 0);  // -30 dB threshold
  ASSERT_EQ(m.setFxParam(2, 0, 5, 1.f), 0);   // Sidechain on
  ASSERT_EQ(m.setSend(1, 2, 0.f, true), 0);
  ASSERT_EQ(m.setToMaster(1, false), 0);      // Master hears only insert 2
  const auto tone = sine(200, 0.25, kRate * 6);
  int64_t pos = 0;
  auto block = [&](bool kick) {  // returns Master peak of one 1 s stretch (last quarter)
    double pk = 0;
    for (int b = 0; b < kRate / 240; ++b) {
      const int n = 240;
      m.clear(n);
      for (int f = 0; f < n; ++f) {
        m.busL(2)[f] = m.busR(2)[f] = tone[pos + f];
        m.busL(1)[f] = m.busR(1)[f] = kick ? 0.9f : 0.f;
      }
      pos += n;
      m.process(n, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
      if (b >= 150)
        for (int f = 0; f < n; ++f) pk = std::max(pk, std::fabs(double(out[f * 2])));
    }
    return pk;
  };
  EXPECT_NEAR(block(false), 0.25, 0.01);  // own tone above threshold, but no sidechain
  EXPECT_LT(block(true), 0.1);            // ducked
  EXPECT_NEAR(block(false), 0.25, 0.02);  // released (120 ms) by the last quarter
  ASSERT_EQ(m.setMute(1, true), 0);
  block(true);
  EXPECT_NEAR(block(true), 0.25, 0.01);   // muted source = silent sidechain
}

TEST(MixerFx, RoutingChangesWhileProcessingNoAllocation) {
  MixRig r;
  r.m.setFx(2, 0, kComp);
  r.m.setFxParam(2, 0, 5, 1.f);
  std::mt19937 rng(3);
  std::uniform_real_distribution<float> u(-1.f, 1.f);
  std::vector<float> x(256);
  gAllocs = 0;
  for (int it = 0; it < 400; ++it) {
    for (auto& v : x) v = u(rng);
    const int s = 1 + it % 32, d = 1 + (it * 7) % 32;
    r.m.setSend(s, d, it % 3 == 0 ? -1.f : 0.8f, it % 5 == 0);
    r.m.setSendPre(s, d, it % 2 == 0);
    if (it % 6 == 0) r.m.setDelay(it % 65, static_cast<float>(it % 500));
    if (it % 7 == 0) r.m.setEqQ(it % 65, it % 3, 2.f);
    if (it % 9 == 0) r.m.setToMaster(1 + it % 32, it % 2 == 0);
    if (it % 4 == 0) r.m.setSolo(1 + it % 32, it % 8 == 0);
    const auto y = r.run(x);
    for (float v : y) ASSERT_TRUE(std::isfinite(v));
  }
  EXPECT_EQ(gAllocs.load(), 0);
}

namespace {
// Max sample-to-sample jump of Master L while `edit` runs mid-stream; DC inputs.
float jumpAcross(Mixer& m, const std::function<void()>& edit, float in1, float in2, int src) {
  std::vector<float> out(Mixer::kMaxBlock * 2), all;
  for (int b = 0; b < 200; ++b) {
    if (b == 100) edit();
    m.clear(240);
    for (int f = 0; f < 240; ++f) {
      m.busL(src)[f] = m.busR(src)[f] = in1;
      m.busL(2)[f] = m.busR(2)[f] = in2;
    }
    m.process(240, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
    for (int f = 0; f < 240; ++f) all.push_back(out[f * 2]);
  }
  float d = 0;
  for (size_t f = 1000; f + 1 < all.size(); ++f) d = std::max(d, std::fabs(all[f + 1] - all[f]));
  return d;
}
}  // namespace

TEST(MixerFx, RemovingSendToLowerInsertIsRamped) {
  Mixer m{kRate};
  ASSERT_EQ(m.setSend(5, 2, 1.f, false), 0);
  ASSERT_EQ(m.setToMaster(5, false), 0);
  EXPECT_LT(jumpAcross(m, [&] { ASSERT_EQ(m.setSend(5, 2, -1.f, false), 0); }, 0.5f, 0.f, 5),
            0.005f);
}

TEST(MixerFx, RemovingSidechainToLowerInsertIsRamped) {
  Mixer m{kRate};
  ASSERT_EQ(m.setFx(2, 0, kComp), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 2, 0.f), 0);  // fastest attack
  ASSERT_EQ(m.setFxParam(2, 0, 3, 0.f), 0);  // fastest release (10 ms)
  ASSERT_EQ(m.setFxParam(2, 0, 5, 1.f), 0);
  ASSERT_EQ(m.setSend(3, 2, 0.f, true), 0);
  ASSERT_EQ(m.setToMaster(3, false), 0);
  EXPECT_LT(jumpAcross(m, [&] { ASSERT_EQ(m.setSend(3, 2, -1.f, true), 0); }, 0.9f, 0.3f, 3),
            0.005f);
}

TEST(MixerFx, SoloedDestinationStillDuckedByUnsoloedSource) {
  Mixer m{kRate};
  std::vector<float> out(Mixer::kMaxBlock * 2);
  ASSERT_EQ(m.setFx(2, 0, kComp), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 0, 0.5f), 0);
  ASSERT_EQ(m.setFxParam(2, 0, 5, 1.f), 0);
  ASSERT_EQ(m.setSend(1, 2, 0.f, true), 0);
  ASSERT_EQ(m.setSolo(2, true), 0);  // kick on 1 is silenced by the solo, still ducks
  auto pk = [&] {
    double p = 0;
    for (int b = 0; b < 200; ++b) {
      m.clear(240);
      for (int f = 0; f < 240; ++f) {
        m.busL(2)[f] = m.busR(2)[f] = 0.25f;
        m.busL(1)[f] = m.busR(1)[f] = 0.9f;
      }
      m.process(240, 1.f, nullptr, nullptr, out.data(), nullptr, nullptr);
      if (b >= 150) p = std::max(p, std::fabs(double(out[0])));
    }
    return p;
  };
  EXPECT_LT(pk(), 0.1);  // ducked; and the kick itself is not heard (would be > 0.9)
  ASSERT_EQ(m.setMute(1, true), 0);
  pk();
  EXPECT_NEAR(pk(), 0.25, 0.01);
}

TEST(Fx, ResetDropsAutomationRamps) {
  for (const int type : {kFilter}) {
    auto f = fx(type);
    const int k = 1;  // filter cutoff / delay feedback
    f->setParam(k, 0.2f);
    f->reset();
    f->setParamAutomated(k, 0.9f, 6400);
    std::vector<float> l(64, 0.f), r(64, 0.f);
    f->process(l.data(), r.data(), 64);  // ramp in flight
    f->setParam(k, 0.5f);
    f->reset();
    EXPECT_FLOAT_EQ(f->smoothedForTest(k), 0.5f) << type;
    f->process(l.data(), r.data(), 1);
    EXPECT_NEAR(f->smoothedForTest(k), 0.5f, 1e-6) << type;  // no leftover ramp
  }
}

TEST(Fx, DelayReadsStayInsideTheBuffer) {
  // 36.2 BPM, 1/8 = 39779.0055 samples: once per lap the read head falls a
  // hair before the buffer start. A constant input without feedback must give
  // a constant output, also while the tempo ramps.
  for (const bool ramp : {false, true}) {
    auto d = fx(kDelay);
    d->setParam(0, 3.f / 8.f);
    d->setParam(1, 0.f);
    d->setParam(2, 0.f);
    d->setTempo(36.2);
    d->reset();
    constexpr int kBlock = 64;
    float l[kBlock], r[kBlock], lo = 1.f, hi = 0.f;
    for (int b = 0; b < (ramp ? 60 : 20) * kRate / kBlock; ++b) {
      if (ramp) d->setRenderTempo(36.2 + (b % 7500) * 0.004);
      std::fill_n(l, kBlock, 0.1f);
      std::fill_n(r, kBlock, 0.1f);
      d->process(l, r, kBlock);
      if (b * kBlock < 3 * kRate) continue;  // settled
      for (int f = 0; f < kBlock; ++f) {
        ASSERT_TRUE(std::isfinite(l[f]) && std::isfinite(r[f]));
        lo = std::min({lo, l[f], r[f]});
        hi = std::max({hi, l[f], r[f]});
      }
    }
    EXPECT_NEAR(lo, 0.2f, 1e-4) << ramp;
    EXPECT_NEAR(hi, 0.2f, 1e-4) << ramp;
  }
}

TEST(Fx, LateSoundsAreAnnounced) {
  // The export tail ends after 200 ms of silence: whatever sounds later than
  // that must have been due (Effect::echoDue) all along.
  constexpr int kBlock = 480;
  std::mt19937 rng(7);
  std::uniform_real_distribution<float> u(0.f, 1.f), nz(-0.8f, 0.8f);
  for (int type = 1; type <= 16; ++type)
    for (int c = 0; c < 12; ++c) {
      auto e = fx(type);
      for (int k = 0; k < e->paramCount(); ++k) e->setParam(k, c == 0 ? 0.f : c == 1 ? 1.f : u(rng));
      e->reset();
      const int burst = c % 3 == 2 ? 30 : 1;  // blocks
      int quiet = 0;
      for (int b = 0; b < 400; ++b) {
        float l[kBlock], r[kBlock];
        for (int f = 0; f < kBlock; ++f) {
          l[f] = b < burst ? nz(rng) : 0.f;
          r[f] = b < burst ? nz(rng) : 0.f;
        }
        e->process(l, r, kBlock);
        for (int f = 0; f < kBlock; ++f) {
          const bool sounds = std::max(std::fabs(l[f]), std::fabs(r[f])) >= Effect::kAudible;
          ASSERT_FALSE(sounds && quiet >= kRate / 5) << type << " set " << c << " block " << b;
          quiet = sounds ? 0 : quiet + 1;
        }
        if (e->echoDue() > 0) quiet = 0;
      }
    }
}
