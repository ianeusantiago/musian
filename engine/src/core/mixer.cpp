#include "core/mixer.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "fx/effect.h"
#include "fx/fx_factory.h"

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
      bus_(static_cast<size_t>(kInserts) * 2 * kMaxBlock, 0.f),
      dryL_(kMaxBlock),
      dryR_(kMaxBlock),
      oldL_(kMaxBlock),
      oldR_(kMaxBlock),
      chainL_(kMaxBlock),
      chainR_(kMaxBlock),
      alignL_(kMaxBlock),
      alignR_(kMaxBlock),
      alignOldL_(kMaxBlock),
      alignOldR_(kMaxBlock),
      sc_(static_cast<size_t>(kInserts) * 2 * kMaxBlock, 0.f) {
  for (int i = 1; i < kInserts; ++i) {
    ctlRt_.level[i][0] = 1.f;
    ctlRt_.order[i - 1] = i;
    sendG_[i][0].init(1.f);
    soloG_[i].init(1.f);
  }
  rt_ = new Routing(ctlRt_);
  for (InsertFx& x : fx_) {
    x.on.init(1.f);
    for (Slot& sl : x.s) {
      sl.xf.init(1.f);
      sl.mix.init(1.f);
      sl.en.init(1.f);
      sl.align.init(1.f);
    }
  }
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

Mixer::~Mixer() {
  collectRouting();
  delete pendingRt_.exchange(nullptr);
  delete rtRetry_;
  delete rt_;
  FxMsg m;
  while (fxQ_.pop(m)) delete m.fx;
  collectFx();
  for (InsertFx& x : fx_)
    for (Slot& sl : x.s) {
      delete sl.fx;
      delete sl.old;
    }
}

void Mixer::collectFx() {
  Effect* e = nullptr;
  while (fxRetireQ_.pop(e)) {
    delete e;
    --fxInFlight_;
  }
}

int Mixer::setFx(int i, int slot, int type) {
  if (!validSlot(i, slot) || fxParamCount(type) < 0) return -1;
  collectFx();
  if (fxInFlight_ >= kFxQueue - 2) return -1;  // retire queue could overflow
  std::unique_ptr<Effect> e = makeEffect(type, sampleRate_, bpm_);
  FxMsg m;
  m.op = FxMsg::Set;
  m.insert = i;
  m.a = slot;
  m.fx = e.get();
  if (!fxQ_.push(m)) return -1;  // full: e is freed here
  ctlFx_[i][slot] = e.release();
  ++fxInFlight_;
  return 0;
}

int Mixer::setFxParam(int i, int slot, int param, float v01) {
  if (!validSlot(i, slot) || !(v01 >= 0.f && v01 <= 1.f)) return -1;
  Effect* e = ctlFx_[i][slot];
  if (!e || param < 0 || param >= e->paramCount()) return -1;
  e->setParam(param, v01);
  return 0;
}

int Mixer::setFxMix(int i, int slot, float mix) {
  if (!validSlot(i, slot) || !(mix >= 0.f && mix <= 1.f)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::Mix;
  m.insert = i;
  m.a = slot;
  m.v = mix;
  return fxQ_.push(m) ? 0 : -1;
}

int Mixer::setFxEnabled(int i, int slot, bool on) {
  if (!validSlot(i, slot)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::Enable;
  m.insert = i;
  m.a = slot;
  m.v = on ? 1.f : 0.f;
  return fxQ_.push(m) ? 0 : -1;
}

int Mixer::setSlotsEnabled(int i, bool on) {
  if (!validInsert(i)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::SlotsOn;
  m.insert = i;
  m.v = on ? 1.f : 0.f;
  return fxQ_.push(m) ? 0 : -1;
}

template <class A>
static void moveIn(A& arr, int from, int to) {
  if (from < to) std::rotate(arr.begin() + from, arr.begin() + from + 1, arr.begin() + to + 1);
  else if (from > to) std::rotate(arr.begin() + to, arr.begin() + from, arr.begin() + from + 1);
}

int Mixer::moveFx(int i, int from, int to) {
  if (!validSlot(i, from) || !validSlot(i, to)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::Move;
  m.insert = i;
  m.a = from;
  m.b = to;
  if (!fxQ_.push(m)) return -1;
  moveIn(ctlFx_[i], from, to);
  return 0;
}

void Mixer::setTempo(double bpm) {
  collectFx();
  bpm_ = bpm;
  for (auto& ins : ctlFx_)
    for (Effect* e : ins)
      if (e) e->setTempo(bpm);
}

void Mixer::setRenderTempo(double bpm) {
  if (bpm == renderBpm_) return;
  renderBpm_ = bpm;
  for (InsertFx& x : fx_)
    for (Slot& sl : x.s) {
      if (sl.fx) sl.fx->setRenderTempo(bpm);
      if (sl.old) sl.old->setRenderTempo(bpm);
    }
}

void Mixer::collectRouting() {
  Routing* r = nullptr;
  while (rtRetireQ_.pop(r)) delete r;
}

bool Mixer::reaches(int from, int to) const {
  std::array<int, kInserts> stack{};
  std::array<bool, kInserts> seen{};
  int top = 0;
  stack[top++] = from;
  seen[from] = true;
  while (top > 0) {
    const int s = stack[--top];
    if (s == to) return true;
    for (int d = 1; d < kInserts; ++d)
      if (ctlRt_.link[s][d] && !seen[d]) {
        seen[d] = true;
        stack[top++] = d;
      }
  }
  return false;
}

void Mixer::publishRouting() {
  collectRouting();
  // Stable topological sort: among ready inserts, always take the one that came
  // first in the previous order. The previous order is valid for any subset of
  // links, so a removal never reorders (a fading link keeps its src before dst).
  std::array<int, kInserts> indeg{}, prev{};
  std::array<bool, kInserts> placed{};
  for (int k = 0; k < kInserts - 1; ++k) prev[k] = ctlRt_.order[k];
  for (int s = 1; s < kInserts; ++s)
    for (int d = 1; d < kInserts; ++d)
      if (ctlRt_.link[s][d]) ++indeg[d];
  for (int k = 0; k < kInserts - 1; ++k) {
    int pick = -1;
    for (int j = 0; j < kInserts - 1 && pick < 0; ++j)
      if (!placed[prev[j]] && indeg[prev[j]] == 0) pick = prev[j];
    placed[pick] = true;
    ctlRt_.order[k] = pick;
    for (int d = 1; d < kInserts; ++d)
      if (ctlRt_.link[pick][d]) --indeg[d];
  }
  delete pendingRt_.exchange(new Routing(ctlRt_), std::memory_order_acq_rel);  // unconsumed
}

int Mixer::setSend(int src, int dst, float level, bool sidechain) {
  if (src < 1 || src >= kInserts || dst < 1 || dst >= kInserts || src == dst ||
      !(level <= 1.25f))  // also rejects NaN
    return -1;
  Routing& r = ctlRt_;
  if (level < 0.f) {
    r.link[src][dst] = r.sc[src][dst] = false;
    r.level[src][dst] = 0.f;
  } else {
    if (!r.link[src][dst] && reaches(dst, src)) return -1;
    r.link[src][dst] = true;
    r.sc[src][dst] = sidechain;
    r.level[src][dst] = sidechain ? 0.f : level;
  }
  publishRouting();
  return 0;
}

int Mixer::setToMaster(int i, bool on) {
  if (i < 1 || i >= kInserts) return -1;
  ctlRt_.level[i][0] = on ? 1.f : 0.f;
  publishRouting();
  return 0;
}

void Mixer::retire(Effect* e) {
  fxRetireQ_.push(e);  // cannot fail: setFx bounds the Set messages in flight
}

// At 0 % mix or disabled the slot passes its input untouched, so the dry path
// leaves the aligned copy over the same ramp.
void Mixer::updateAlign(Slot& sl, bool snap) {
  const float t = sl.mix.target > 0.f && sl.en.target > 0.f ? 1.f : 0.f;
  if (snap) sl.align.init(t);
  else sl.align.set(t, fade_);
}

void Mixer::drainFx() {
  FxMsg fm;
  while (fxQ_.pop(fm)) applyFx(fm);
}

void Mixer::applyFx(const FxMsg& m) {
  InsertFx& x = fx_[m.insert];
  switch (m.op) {
    case FxMsg::Set: {
      Slot& sl = x.s[m.a];
      if (sl.fading) {
        retire(sl.old);
        sl.old = nullptr;
        sl.fading = false;
      }
      Effect* displaced = sl.fx;
      // Params stored since construction (project load) apply from the first
      // sample: snap the smoothers instead of gliding from the defaults.
      if (m.fx) {
        m.fx->setRenderTempo(renderBpm_);
        m.fx->reset();
      }
      sl.fx = m.fx;
      if (!x.quiet && (displaced || m.fx) && sl.en.target > 0.f && x.on.target > 0.f) {
        sl.old = displaced;  // crossfade old -> new over 10 ms
        sl.fading = true;
        sl.xf.init(0.f);
        sl.xf.set(1.f, fade_);
      } else {
        retire(displaced);
      }
      break;
    }
    case FxMsg::Mix: {
      Slot& sl = x.s[m.a];
      if (x.quiet) sl.mix.init(m.v);
      else sl.mix.set(m.v, fade_);
      updateAlign(sl, x.quiet);
      break;
    }
    case FxMsg::Enable: {
      Slot& sl = x.s[m.a];
      if (m.v > 0.f && sl.en.cur == 0.f && sl.en.left == 0) sl.needReset = true;  // no stale tail
      if (x.quiet) sl.en.init(m.v);
      else sl.en.set(m.v, fade_);
      updateAlign(sl, x.quiet);
      break;
    }
    case FxMsg::SlotsOn:
      if (m.v > 0.f && x.on.cur == 0.f && x.on.left == 0) x.needReset = true;
      if (x.quiet) x.on.init(m.v);
      else x.on.set(m.v, fade_);
      break;
    case FxMsg::Move: moveIn(x.s, m.a, m.b); break;
  }
}

void Mixer::resetTails() {
  for (int i = 0; i < kInserts; ++i) {
    for (Slot& sl : fx_[i].s) {
      if (sl.fx) sl.fx->reset();
      if (sl.old) sl.old->reset();
    }
    for (auto& st : st_[i].s) st[0] = st[1] = BiquadState{};
  }
}

void Mixer::beginExport() {
  for (InsertFx& x : fx_) x.quiet = true;  // pending edits land at once
  drainFx();
  for (InsertFx& x : fx_) {
    x.on.init(x.on.target);
    x.needReset = false;
    for (Slot& sl : x.s) {
      if (sl.fading) {
        retire(sl.old);
        sl.old = nullptr;
        sl.fading = false;
      }
      sl.mix.init(sl.mix.target);
      sl.en.init(sl.en.target);
      updateAlign(sl, true);
      sl.needReset = false;
      if (sl.fx) sl.fx->beginExport();
    }
  }
  for (Params& p : params_) {
    p.vol.beginExport();
    p.pan.beginExport();
  }
  snap_ = true;
}

void Mixer::endExport() {
  snap_ = false;
  for (InsertFx& x : fx_)
    for (Slot& sl : x.s)
      if (sl.fx) sl.fx->endExport();
  for (Params& p : params_) {
    p.vol.endExport();
    p.pan.endExport();
  }
}

std::array<bool, Mixer::kInserts> Mixer::audibleInserts() const {
  std::array<bool, kInserts> on{};
  const auto open = [&](int i) { return st_[i].gate.target != 0.f && st_[i].vol.target > kClosed; };
  on[0] = open(0);
  for (int k = kInserts - 2; k >= 0; --k) {  // destinations first
    const int i = rt_->order[k];
    if (!open(i) || soloG_[i].target == 0.f) continue;
    for (int d = 0; d < kInserts && !on[i]; ++d) on[i] = rt_->level[i][d] > 0.f && on[d];
  }
  return on;
}

int Mixer::echoDue() const {
  int due = 0;
  const auto audible = audibleInserts();
  for (int i = 0; i < kInserts; ++i) {
    const InsertFx& x = fx_[i];
    if (!audible[i] || x.on.target == 0.f) continue;
    for (const Slot& sl : x.s)
      if (sl.fx && sl.en.target > 0.f && sl.mix.target > 0.f) due = std::max(due, sl.fx->echoDue());
  }
  return due;
}

void Mixer::processSlots(int i, int n) {
  InsertFx& x = fx_[i];
  float* L = busL(i);
  float* R = busR(i);
  float inPk = 0.f;
  for (int f = 0; f < n; ++f) inPk = std::max(inPk, std::max(std::fabs(L[f]), std::fabs(R[f])));
  if (x.on.cur == 0.f && x.on.left == 0) {  // switch off: bit-exact bypass
    x.quiet = inPk == 0.f;
    return;
  }
  for (Slot& sl : x.s) {
    if (sl.fx) sl.fx->setSidechain(scL(i), scR(i));
    if (sl.old) sl.old->setSidechain(scL(i), scR(i));
  }
  if (x.needReset) {
    for (Slot& sl : x.s)
      if (sl.fx) sl.fx->reset();
    x.needReset = false;
  }
  const bool chainRamp = x.on.left > 0 || x.on.cur != 1.f;
  if (chainRamp) {
    std::memcpy(chainL_.data(), L, sizeof(float) * static_cast<size_t>(n));
    std::memcpy(chainR_.data(), R, sizeof(float) * static_cast<size_t>(n));
  }
  const size_t bytes = sizeof(float) * static_cast<size_t>(n);
  for (Slot& sl : x.s) {
    if (!sl.fx && !sl.fading) continue;
    if (sl.en.cur == 0.f && sl.en.left == 0) {  // disabled: bit-exact bypass
      if (sl.fading) {
        retire(sl.old);
        sl.old = nullptr;
        sl.fading = false;
      }
      continue;
    }
    if (sl.needReset) {
      if (sl.fx) sl.fx->reset();
      sl.needReset = false;
    }
    std::memcpy(alignL_.data(), L, bytes);
    std::memcpy(alignR_.data(), R, bytes);
    if (!sl.fading && sl.en.left == 0 && sl.mix.left == 0 && sl.mix.cur == 1.f) {
      sl.fx->process(L, R, n);
      sl.fx->alignDry(alignL_.data(), alignR_.data(), n);  // keeps its state warm
      sl.align.init(1.f);  // the dry path is silent
      continue;
    }
    std::memcpy(dryL_.data(), L, bytes);
    std::memcpy(dryR_.data(), R, bytes);
    if (sl.fx) {
      sl.fx->process(L, R, n);
      sl.fx->alignDry(alignL_.data(), alignR_.data(), n);
    }
    if (sl.fading) {
      std::memcpy(oldL_.data(), dryL_.data(), bytes);
      std::memcpy(oldR_.data(), dryR_.data(), bytes);
      std::memcpy(alignOldL_.data(), dryL_.data(), bytes);
      std::memcpy(alignOldR_.data(), dryR_.data(), bytes);
      if (sl.old) {
        sl.old->process(oldL_.data(), oldR_.data(), n);
        sl.old->alignDry(alignOldL_.data(), alignOldR_.data(), n);
      }
      for (int f = 0; f < n; ++f) {
        const float w = sl.xf.next();
        L[f] = oldL_[f] + (L[f] - oldL_[f]) * w;
        R[f] = oldR_[f] + (R[f] - oldR_[f]) * w;
        alignL_[f] = alignOldL_[f] + (alignL_[f] - alignOldL_[f]) * w;
        alignR_[f] = alignOldR_[f] + (alignR_[f] - alignOldR_[f]) * w;
      }
      if (sl.xf.left == 0) {
        retire(sl.old);
        sl.old = nullptr;
        sl.fading = false;
      }
    }
    for (int f = 0; f < n; ++f) {
      const float m = sl.mix.next() * sl.en.next(), a = sl.align.next();
      // Unshifted dry (every effect without alignDry) is used as is: bit-exact.
      const float shiftL = alignL_[f] - dryL_[f], shiftR = alignR_[f] - dryR_[f];
      const float dl = shiftL == 0.f ? dryL_[f] : dryL_[f] + shiftL * a;
      const float dr = shiftR == 0.f ? dryR_[f] : dryR_[f] + shiftR * a;
      L[f] = dl + (L[f] - dl) * m;
      R[f] = dr + (R[f] - dr) * m;
    }
  }
  if (chainRamp)
    for (int f = 0; f < n; ++f) {
      const float g = x.on.next();
      L[f] = chainL_[f] + (L[f] - chainL_[f]) * g;
      R[f] = chainR_[f] + (R[f] - chainR_[f]) * g;
    }
  float outPk = 0.f;
  for (int f = 0; f < n; ++f) outPk = std::max(outPk, std::max(std::fabs(L[f]), std::fabs(R[f])));
  if (!std::isfinite(outPk)) {  // an effect blew up: silence and clear tails
    std::memset(L, 0, bytes);
    std::memset(R, 0, bytes);
    for (Slot& sl : x.s) {
      if (sl.fx) sl.fx->reset();
      if (sl.old) sl.old->reset();
    }
    outPk = 0.f;
  }
  x.quiet = inPk == 0.f && outPk == 0.f;
}

void Mixer::automateVolume(int i, float v, int frames) {
  if (!validInsert(i) || !(v >= 0.f && v <= 1.25f)) return;
  params_[i].vol.automate(v);
  st_[i].vol.set(v, std::max(1, frames));
}
void Mixer::automatePan(int i, float p, int frames) {
  if (!validInsert(i) || !(p >= -1.f && p <= 1.f)) return;
  params_[i].pan.automate(p);
  st_[i].pan.set(p, std::max(1, frames));
}
void Mixer::automateFxParam(int i, int slot, int param, float v01, int frames) {
  if (!validSlot(i, slot) || !(v01 >= 0.f && v01 <= 1.f)) return;
  Effect* e = fx_[i].s[slot].fx;
  if (e && param >= 0 && param < e->paramCount()) e->setParamAutomated(param, v01, frames);
}
int Mixer::fxParamCountAt(int i, int slot) const {
  if (!validSlot(i, slot) || !ctlFx_[i][slot]) return -1;
  return ctlFx_[i][slot]->paramCount();
}

int Mixer::setVolume(int i, float v) {
  if (!validInsert(i) || !(v >= 0.f && v <= 1.25f)) return -1;
  params_[i].vol.set(v);
  return 0;
}
int Mixer::setPan(int i, float p) {
  if (!validInsert(i) || !(p >= -1.f && p <= 1.f)) return -1;
  params_[i].pan.set(p);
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
  glide(s.vol, p.vol.get());
  glide(s.pan, p.pan.get());
  glide(s.sep, p.sep.load(std::memory_order_acquire));
  glide(s.phase, p.phase.load(std::memory_order_acquire) ? -1.f : 1.f);
  glide(s.swap, p.swap.load(std::memory_order_acquire) ? 1.f : 0.f);
  glide(s.gate, gateTarget);
  const bool eq = s.on[0] || s.on[1] || s.on[2];
  float* L = busL(i);
  float* R = busR(i);
  if (eq)
    for (int f = 0; f < n; ++f) {
      double dl = L[f], dr = R[f];
      for (int k = 0; k < kBands; ++k) {
        if (!s.on[k]) continue;
        dl = s.s[k][0].process(s.c[k], dl);
        dr = s.s[k][1].process(s.c[k], dr);
      }
      L[f] = static_cast<float>(dl);
      R[f] = static_cast<float>(dr);
    }
  processSlots(i, n);
  float pl = 0.f, pr = 0.f;
  for (int f = 0; f < n; ++f) {
    float l = L[f], r = R[f];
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
    if (meters_) {
      atomicMax(peak_[i * 2], pl);
      atomicMax(peak_[i * 2 + 1], pr);
    }
  }
}

void Mixer::process(int n, float masterVolume, const float* extraL, const float* extraR,
                    float* out, float* peakL, float* peakR) {
  FxMsg fm;
  while (fxQ_.pop(fm)) applyFx(fm);
  EqMsg m;
  while (eqQ_.pop(m)) {
    State& s = st_[m.insert];
    for (int k = 0; k < kBands; ++k) {
      if (m.on[k] && !s.on[k]) s.s[k][0] = s.s[k][1] = BiquadState{};
      s.on[k] = m.on[k];
      s.c[k] = m.c[k];
    }
  }

  if (Routing* p = pendingRt_.exchange(nullptr, std::memory_order_acq_rel)) {
    if (rtRetry_ && rtRetireQ_.push(rtRetry_)) rtRetry_ = nullptr;
    if (!rtRetireQ_.push(rt_)) {
      if (!rtRetry_) rtRetry_ = rt_;  // else leaked: cannot free here (never seen in practice)
    }
    rt_ = p;
  }
  const Routing& rt = *rt_;
  const size_t bytes = sizeof(float) * static_cast<size_t>(n);
  for (int i = 0; i < kInserts; ++i) {
    std::memset(scL(i), 0, bytes);
    std::memset(scR(i), 0, bytes);
  }

  // Solo: a soloed insert keeps the inserts it feeds (its sends, e.g. a shared
  // reverb) and the inserts that feed it (a soloed bus keeps its sources);
  // sidechain links do not keep their source audible.
  bool anySolo = false;
  for (int i = 0; i < kInserts; ++i) {
    solo_[i] = params_[i].solo.load(std::memory_order_acquire);
    anySolo = anySolo || solo_[i];
  }
  if (anySolo) {
    down_ = solo_;
    up_ = solo_;
    for (int k = 0; k < kInserts - 1; ++k) {
      const int s = rt.order[k];
      if (down_[s])
        for (int d = 1; d < kInserts; ++d)
          if (rt.link[s][d] && !rt.sc[s][d]) down_[d] = true;
    }
    for (int k = kInserts - 2; k >= 0; --k) {
      const int s = rt.order[k];
      for (int d = 1; d < kInserts; ++d)
        if (rt.link[s][d] && !rt.sc[s][d] && up_[d]) up_[s] = true;
    }
  }
  const auto gateFor = [&](int i) {
    const Params& p = params_[i];
    if (p.mute.load(std::memory_order_acquire)) return 0.f;
    return 1.f;
  };
  // Solo gates only the audio routes (applied after the sidechain copies):
  // a source silenced by another insert's solo still feeds its sidechain links.
  const auto soloFor = [&](int i) { return (anySolo && !down_[i] && !up_[i]) ? 0.f : 1.f; };

  float* ML = busL(0);
  float* MR = busR(0);
  // Soloing an insert silences sources routed straight to Master (unless
  // Master itself is soloed); Master's own mute is its insert gate below.
  glide(direct_, anySolo && !solo_[0] ? 0.f : 1.f);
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
  done_.fill(false);
  for (int k = 0; k < kInserts - 1; ++k) {
    const int i = rt.order[k];
    processInsert(i, n, gateFor(i));
    done_[i] = true;
    float* L = busL(i);
    float* R = busR(i);
    for (int sc = 1; sc >= 0; --sc) {
      if (!sc) {
        Ramp& sg = soloG_[i];
        glide(sg, soloFor(i));
        if (sg.left > 0 || sg.cur != 1.f)
          for (int f = 0; f < n; ++f) {
            const float v = sg.next();
            L[f] *= v;
            R[f] *= v;
          }
      }
      for (int d = sc ? 1 : 0; d < kInserts; ++d) {
        Ramp& g = sc ? scG_[i][d] : sendG_[i][d];
        glide(g, sc ? (rt.sc[i][d] ? 1.f : 0.f) : rt.level[i][d]);
        if (g.cur == 0.f && g.left == 0) continue;
        if (d != 0 && done_[d]) {  // cannot happen with the stable order; stay safe
          g.init(g.target);
          continue;
        }
        float* DL = sc ? scL(d) : busL(d);
        float* DR = sc ? scR(d) : busR(d);
        if (g.left == 0) {
          const float v = g.cur;
          for (int f = 0; f < n; ++f) {
            DL[f] += L[f] * v;
            DR[f] += R[f] * v;
          }
        } else {
          for (int f = 0; f < n; ++f) {
            const float v = g.next();
            DL[f] += L[f] * v;
            DR[f] += R[f] * v;
          }
        }
      }
    }
  }
  processInsert(0, n, params_[0].mute.load(std::memory_order_acquire) ? 0.f : 1.f);
  snap_ = false;

  float pl = 0.f, pr = 0.f;
  for (int f = 0; f < n; ++f) {
    const float l = std::isfinite(ML[f]) ? ML[f] * masterVolume : 0.f;
    const float r = std::isfinite(MR[f]) ? MR[f] * masterVolume : 0.f;
    out[f * 2] = l;
    out[f * 2 + 1] = r;
    pl = std::max(pl, std::fabs(l));
    pr = std::max(pr, std::fabs(r));
  }
  if (meters_) {
    atomicMax(peak_[0], pl);
    atomicMax(peak_[1], pr);
  }
  if (peakL) *peakL = pl;
  if (peakR) *peakR = pr;
}

}  // namespace musian
