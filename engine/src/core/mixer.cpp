#include "core/mixer.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#if defined(__SSE__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 1)
#include <xmmintrin.h>
#define MUSIAN_HAS_SSE 1
#endif

namespace musian {

namespace {
constexpr float kDefaultFreq[Mixer::kBands] = {100.f, 1000.f, 8000.f};
constexpr double kPeakQ = 0.7;
// The cookbook shelf reaches half its gain at f0; the API's freq is where the
// full gain is reached, so the corner sits this factor inside the band.
constexpr double kShelfCorner = 2.5;

void atomicMax(std::atomic<float>& a, float v) {
  float cur = a.load(std::memory_order_relaxed);
  while (v > cur && !a.compare_exchange_weak(cur, v, std::memory_order_relaxed)) {
  }
}
}  // namespace

ScopedFlushDenormals::ScopedFlushDenormals() {
#ifdef MUSIAN_HAS_SSE
  old_ = _mm_getcsr();
  _mm_setcsr(old_ | 0x8040u);  // FTZ | DAZ
#endif
}

ScopedFlushDenormals::~ScopedFlushDenormals() {
#ifdef MUSIAN_HAS_SSE
  _mm_setcsr(old_);
#endif
}

Mixer::Mixer(int sampleRate)
    : sampleRate_(sampleRate),
      fade_(std::max(1, sampleRate / 100)),
      bus_(static_cast<size_t>(kInserts) * 2 * kMaxBlock, 0.f) {
  for (State& s : st_) {
    s.vol.init(1.f);
    s.pan.init(0.f);
    s.gate.init(1.f);
    s.sep.init(0.f);
    s.phase.init(1.f);
    s.swap.init(0.f);
  }
  direct_.init(1.f);
  for (auto& p : peak_) p.store(0.f);
  for (auto& b : bands_)
    for (int k = 0; k < kBands; ++k) b[k] = {kDefaultFreq[k], 0.f};
}

int Mixer::setVolume(int i, float v) {
  if (!validInsert(i) || !(v >= 0.f && v <= 1.25f)) return -1;
  params_[i].vol.store(v, std::memory_order_release);
  return 0;
}
int Mixer::setPan(int i, float p) {
  if (!validInsert(i) || !(p >= -1.f && p <= 1.f)) return -1;
  params_[i].pan.store(p, std::memory_order_release);
  return 0;
}
int Mixer::setStereoSep(int i, float s) {
  if (!validInsert(i) || !(s >= -1.f && s <= 1.f)) return -1;
  params_[i].sep.store(s, std::memory_order_release);
  return 0;
}
#define MUSIAN_BOOL_SETTER(name, field)                         \
  int Mixer::name(int i, bool v) {                              \
    if (!validInsert(i)) return -1;                             \
    params_[i].field.store(v, std::memory_order_release);       \
    return 0;                                                   \
  }
MUSIAN_BOOL_SETTER(setMute, mute)
MUSIAN_BOOL_SETTER(setSolo, solo)
MUSIAN_BOOL_SETTER(setPhaseInvert, phase)
MUSIAN_BOOL_SETTER(setSwap, swap)
#undef MUSIAN_BOOL_SETTER

int Mixer::setEq(int i, int band, float freqHz, float gainDb) {
  if (!validInsert(i) || band < 0 || band >= kBands || !(freqHz >= 20.f && freqHz <= 20000.f) ||
      !(gainDb >= -18.f && gainDb <= 18.f))
    return -1;
  bands_[i][band] = {freqHz, gainDb};
  eqDirty_[i] = true;
  flushEq();
  return 0;
}

void Mixer::flushEq() {
  const double rate = static_cast<double>(sampleRate_);
  for (int i = 0; i < kInserts; ++i) {
    if (!eqDirty_[i]) continue;
    EqMsg m;
    m.insert = i;
    for (int k = 0; k < kBands; ++k) {
      const Band& b = bands_[i][k];
      m.on[k] = b.gain != 0.f;
      if (!m.on[k]) continue;
      const double f = b.freq, g = b.gain;
      m.c[k] = k == 0   ? biquad::lowShelf(f * kShelfCorner, g, rate)
               : k == 1 ? biquad::peak(f, g, kPeakQ, rate)
                        : biquad::highShelf(f / kShelfCorner, g, rate);
    }
    if (!eqQ_.push(m)) return;  // full: retried on the next setEq
    eqDirty_[i] = false;
  }
}

int Mixer::peaks(float* out) {
  if (!out) return -1;
  for (int k = 0; k < kInserts * 2; ++k) out[k] = peak_[k].exchange(0.f);
  return 0;
}

void Mixer::clear(int n) {
  for (int i = 0; i < kInserts; ++i) {
    std::memset(busL(i), 0, sizeof(float) * static_cast<size_t>(n));
    std::memset(busR(i), 0, sizeof(float) * static_cast<size_t>(n));
  }
}

void Mixer::processInsert(int i, int n, float gateTarget) {
  Params& p = params_[i];
  State& s = st_[i];
  s.vol.set(p.vol.load(std::memory_order_acquire), fade_);
  s.pan.set(p.pan.load(std::memory_order_acquire), fade_);
  s.sep.set(p.sep.load(std::memory_order_acquire), fade_);
  s.phase.set(p.phase.load(std::memory_order_acquire) ? -1.f : 1.f, fade_);
  s.swap.set(p.swap.load(std::memory_order_acquire) ? 1.f : 0.f, fade_);
  s.gate.set(gateTarget, fade_);
  const bool eq = s.on[0] || s.on[1] || s.on[2];
  float* L = busL(i);
  float* R = busR(i);
  float pl = 0.f, pr = 0.f;
  for (int f = 0; f < n; ++f) {
    float l = L[f], r = R[f];
    if (eq) {
      double dl = l, dr = r;
      for (int k = 0; k < kBands; ++k) {
        if (!s.on[k]) continue;
        dl = s.s[k][0].process(s.c[k], dl);
        dr = s.s[k][1].process(s.c[k], dr);
      }
      l = static_cast<float>(dl);
      r = static_cast<float>(dr);
    }
    const float sep = s.sep.next();
    if (sep != 0.f) {
      const float mid = 0.5f * (l + r), side = 0.5f * (l - r) * (1.f + sep);
      l = mid + side;
      r = mid - side;
    }
    const float ph = s.phase.next();
    l *= ph;
    r *= ph;
    const float w = s.swap.next();
    const float sl = l + (r - l) * w, sr = r + (l - r) * w;
    const float pan = s.pan.next();
    const float g = s.vol.next() * s.gate.next();
    l = sl * g * (pan > 0.f ? 1.f - pan : 1.f);
    r = sr * g * (pan < 0.f ? 1.f + pan : 1.f);
    if (!std::isfinite(l) || !std::isfinite(r)) {
      l = r = 0.f;
      for (auto& st : s.s) st[0] = st[1] = BiquadState{};
    }
    L[f] = l;
    R[f] = r;
    pl = std::max(pl, std::fabs(l));
    pr = std::max(pr, std::fabs(r));
  }
  if (i != 0) {
    atomicMax(peak_[i * 2], pl);
    atomicMax(peak_[i * 2 + 1], pr);
  }
}

void Mixer::process(int n, float masterVolume, const float* extraL, const float* extraR,
                    float* out, float* peakL, float* peakR) {
  EqMsg m;
  while (eqQ_.pop(m)) {
    State& s = st_[m.insert];
    for (int k = 0; k < kBands; ++k) {
      if (m.on[k] && !s.on[k]) s.s[k][0] = s.s[k][1] = BiquadState{};
      s.on[k] = m.on[k];
      s.c[k] = m.c[k];
    }
  }

  bool anySolo = false;
  for (const Params& p : params_) anySolo = anySolo || p.solo.load(std::memory_order_acquire);
  const auto gateFor = [&](int i) {
    const Params& p = params_[i];
    if (p.mute.load(std::memory_order_acquire)) return 0.f;
    return (anySolo && !p.solo.load(std::memory_order_acquire)) ? 0.f : 1.f;
  };

  float* ML = busL(0);
  float* MR = busR(0);
  // Soloing an insert silences sources routed straight to Master (unless
  // Master itself is soloed); Master's own mute is its insert gate below.
  direct_.set(anySolo && !params_[0].solo.load(std::memory_order_acquire) ? 0.f : 1.f, fade_);
  for (int f = 0; f < n; ++f) {
    const float g = direct_.next();
    ML[f] *= g;
    MR[f] *= g;
  }
  if (extraL && extraR)
    for (int f = 0; f < n; ++f) {
      ML[f] += extraL[f];
      MR[f] += extraR[f];
    }
  for (int i = 1; i < kInserts; ++i) {
    processInsert(i, n, gateFor(i));
    const float* L = busL(i);
    const float* R = busR(i);
    for (int f = 0; f < n; ++f) {
      ML[f] += L[f];
      MR[f] += R[f];
    }
  }
  processInsert(0, n, params_[0].mute.load(std::memory_order_acquire) ? 0.f : 1.f);

  float pl = 0.f, pr = 0.f;
  for (int f = 0; f < n; ++f) {
    const float l = std::isfinite(ML[f]) ? ML[f] * masterVolume : 0.f;
    const float r = std::isfinite(MR[f]) ? MR[f] * masterVolume : 0.f;
    out[f * 2] = l;
    out[f * 2 + 1] = r;
    pl = std::max(pl, std::fabs(l));
    pr = std::max(pr, std::fabs(r));
  }
  atomicMax(peak_[0], pl);
  atomicMax(peak_[1], pr);
  if (peakL) *peakL = pl;
  if (peakR) *peakR = pr;
}

}  // namespace musian
