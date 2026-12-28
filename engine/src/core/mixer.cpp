#include "core/mixer.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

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
constexpr float kDefaultQ[Mixer::kBands] = {0.70710678f, 0.7f, 0.70710678f};
// The cookbook shelf reaches half its gain at f0; the API's freq is where the
// full gain is reached, so the corner sits this factor inside the band.
constexpr double kShelfCorner = 2.5;

void atomicMax(std::atomic<float>& a, float v) {
  float cur = a.load(std::memory_order_relaxed);
  while (v > cur && !a.compare_exchange_weak(cur, v, std::memory_order_relaxed)) {
  }
}
// n >= 1 equal samples starting with a zero (fast in Debug builds too).
bool silent(const float* x, int n) {
  return x[0] == 0.f && std::memcmp(x, x + 1, sizeof(float) * static_cast<size_t>(n - 1)) == 0;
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
      eqQ_(std::make_unique<SpscQueue<EqMsg, kEqQueue>>()),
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
      fxQ_(std::make_unique<SpscQueue<FxMsg, kFxQueue>>()),
      fxRetireQ_(std::make_unique<SpscQueue<Effect*, kFxQueue>>()),
      ctlRt_(std::make_unique<Routing>()),
      sc_(static_cast<size_t>(kInserts) * 2 * kMaxBlock, 0.f),
      links_(static_cast<size_t>(kInserts) * kInserts),
      sendLv_(std::make_unique<AutoValue[]>(static_cast<size_t>(kInserts) * kInserts)),
      preL_(kMaxBlock),
      preR_(kMaxBlock) {
  for (int i = 1; i < kInserts; ++i) {
    ctlRt_->toMaster[i] = true;
    ctlRt_->order[i - 1] = i;
    link(i, 0).g.init(1.f);
    nDst_[i] = 1;  // Master
    soloG_[i].init(1.f);
  }
  rt_ = new Routing(*ctlRt_);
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
    for (int k = 0; k < kBands; ++k) b[k] = {kDefaultFreq[k], 0.f, kDefaultQ[k]};
}

Mixer::~Mixer() {
  collectRouting();
  delete pendingRt_.exchange(nullptr);
  delete rtRetry_;
  delete rt_;
  for (auto& d : delay_) delete d.load();
  FxMsg m;
  while (fxQ_->pop(m)) delete m.fx;
  collectFx();
  for (InsertFx& x : fx_)
    for (Slot& sl : x.s) {
      delete sl.fx;
      delete sl.old;
    }
}

void Mixer::collectFx() {
  Effect* e = nullptr;
  while (fxRetireQ_->pop(e)) {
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
  if (!fxQ_->push(m)) return -1;  // full: e is freed here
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
  return fxQ_->push(m) ? 0 : -1;
}

int Mixer::setFxEnabled(int i, int slot, bool on) {
  if (!validSlot(i, slot)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::Enable;
  m.insert = i;
  m.a = slot;
  m.v = on ? 1.f : 0.f;
  return fxQ_->push(m) ? 0 : -1;
}

int Mixer::setSlotsEnabled(int i, bool on) {
  if (!validInsert(i)) return -1;
  collectFx();
  FxMsg m;
  m.op = FxMsg::SlotsOn;
  m.insert = i;
  m.v = on ? 1.f : 0.f;
  return fxQ_->push(m) ? 0 : -1;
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
  if (!fxQ_->push(m)) return -1;
  moveIn(ctlFx_[i], from, to);
  return 0;
}

ScopePoint* Mixer::scopePoint(int i, int slot) {
  if (slot == -1) return validInsert(i) ? &scope_[i] : nullptr;
  return validSlot(i, slot) && ctlFx_[i][slot] ? ctlFx_[i][slot]->scopePoint() : nullptr;
}

ScopeSource* Mixer::scopeSource(int i, int slot) {
  const ScopePoint* p = scopePoint(i, slot);
  return p ? p->source.get() : nullptr;
}

int Mixer::watchScope(int i, int slot, bool on, const std::function<void()>& quiesce) {
  ScopePoint* p = scopePoint(i, slot);
  if (!p || (!on && !p->source)) return -1;
  if (!on) {
    if (--p->source->watchers > 0) return 0;
    p->tap.store(nullptr, std::memory_order_seq_cst);
    quiesce();
    p->source.reset();
    return 0;
  }
  if (!p->source) {
    int used = 0;
    if (slot == -1) {
      for (const ScopePoint& q : scope_) used += q.source ? 1 : 0;
    } else {
      for (auto& ins : ctlFx_)
        for (Effect* e : ins)
          if (const ScopePoint* q = e ? e->scopePoint() : nullptr) used += q->source ? 1 : 0;
    }
    if (used >= (slot == -1 ? kMaxInsertTaps : kMaxFxTaps)) return -2;
    p->source = std::make_unique<ScopeSource>(sampleRate_);
    p->tap.store(&p->source->tap, std::memory_order_seq_cst);
  }
  ++p->source->watchers;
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
      if (ctlRt_->link[s][d] && !seen[d]) {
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
  for (int k = 0; k < kInserts - 1; ++k) prev[k] = ctlRt_->order[k];
  for (int s = 1; s < kInserts; ++s)
    for (int d = 1; d < kInserts; ++d)
      if (ctlRt_->link[s][d]) ++indeg[d];
  for (int k = 0; k < kInserts - 1; ++k) {
    int pick = -1;
    for (int j = 0; j < kInserts - 1 && pick < 0; ++j)
      if (!placed[prev[j]] && indeg[prev[j]] == 0) pick = prev[j];
    placed[pick] = true;
    ctlRt_->order[k] = pick;
    for (int d = 1; d < kInserts; ++d)
      if (ctlRt_->link[pick][d]) --indeg[d];
  }
  delete pendingRt_.exchange(new Routing(*ctlRt_), std::memory_order_acq_rel);  // unconsumed
}

int Mixer::setSend(int src, int dst, float level, bool sidechain) {
  if (!validSend(src, dst) || !(level <= 1.25f)) return -1;  // also rejects NaN
  Routing& r = *ctlRt_;
  if (level < 0.f) {
    r.link[src][dst] = r.sc[src][dst] = r.pre[src][dst] = false;
  } else {
    if (!r.link[src][dst] && reaches(dst, src)) return -1;
    if (!sidechain) sendLevel(src, dst).set(level);
    if (r.link[src][dst] && r.sc[src][dst] == sidechain) return 0;  // only the level
    r.link[src][dst] = true;
    r.sc[src][dst] = sidechain;
  }
  publishRouting();
  return 0;
}

int Mixer::setSendPre(int src, int dst, bool pre) {
  if (!validSend(src, dst) || !ctlRt_->link[src][dst]) return -1;
  if (ctlRt_->pre[src][dst] == pre) return 0;
  ctlRt_->pre[src][dst] = pre;
  publishRouting();
  return 0;
}

int Mixer::setToMaster(int i, bool on) {
  if (i < 1 || i >= kInserts) return -1;
  ctlRt_->toMaster[i] = on;
  publishRouting();
  return 0;
}

void Mixer::retire(Effect* e) {
  fxRetireQ_->push(e);  // cannot fail: setFx bounds the Set messages in flight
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
  while (fxQ_->pop(fm)) applyFx(fm);
  adoptRouting();
}

void Mixer::adoptRouting() {
  Routing* p = pendingRt_.exchange(nullptr, std::memory_order_acq_rel);
  if (!p) return;
  if (rtRetry_ && rtRetireQ_.push(rtRetry_)) rtRetry_ = nullptr;
  if (!rtRetireQ_.push(rt_)) {
    if (!rtRetry_) rtRetry_ = rt_;  // else leaked: cannot free here (never seen in practice)
  }
  rt_ = p;
  const auto on = [](const Ramp& r) { return r.cur != 0.f || r.left > 0; };
  for (int i = 1; i < kInserts; ++i) {
    int k = 0;
    for (int d = 0; d < kInserts; ++d)
      if ((d == 0 ? p->toMaster[i] : p->link[i][d]) || on(link(i, d).g) || on(link(i, d).sc))
        dst_[i][k++] = static_cast<uint8_t>(d);
    nDst_[i] = k;
  }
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
      x.empty = false;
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
    if (DelayLine* d = delay_[i].load(std::memory_order_acquire); d && d->zeros < d->cap) {
      std::fill(d->buf.begin(), d->buf.end(), 0.f);
      d->zeros = d->quietPost = d->quietPre = d->cap;
    }
  }
}

void Mixer::beginExport() {
  for (InsertFx& x : fx_) x.quiet = true;  // pending edits land at once
  drainFx();
  do {  // edits that found the queue full too
    flushEq();
    drainEq();
  } while (std::find(eqDirty_.begin(), eqDirty_.end(), true) != eqDirty_.end());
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
  for (int k = 0; k < kInserts * kInserts; ++k) sendLv_[static_cast<size_t>(k)].beginExport();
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
  for (int k = 0; k < kInserts * kInserts; ++k) sendLv_[static_cast<size_t>(k)].endExport();
}

Mixer::Reach Mixer::reach() const {
  Reach a;
  a.post[0] = st_[0].gate.target != 0.f;
  a.in[0] = a.post[0] && st_[0].vol.target > kClosed;
  for (int k = kInserts - 2; k >= 0; --k) {  // destinations first
    const int i = rt_->order[k];
    if (st_[i].gate.target == 0.f || soloG_[i].target == 0.f) continue;
    for (int j = 0; j < nDst_[i]; ++j) {
      const int d = dst_[i][j];
      const Link& ln = link(i, d);
      if (ln.g.target > 0.f && a.in[d]) (ln.pre.target > 0.f ? a.pre : a.post)[i] = true;
    }
    a.in[i] = a.pre[i] || (a.post[i] && st_[i].vol.target > kClosed);
  }
  return a;
}

std::array<bool, Mixer::kInserts> Mixer::audibleInserts() const { return reach().in; }

int Mixer::echoDue() const {
  int due = 0;
  const Reach a = reach();
  for (int i = 0; i < kInserts; ++i) {
    // Sound inside a delay line has passed the fader, not the mute.
    if (const DelayLine* d = delay_[i].load(std::memory_order_acquire)) {
      const int len = d->xf.left > 0 ? std::max(d->cur, d->old) : d->cur;
      if (a.post[i]) due = std::max(due, len - d->quietPost);
      if (a.pre[i]) due = std::max(due, len - d->quietPre);
    }
    const InsertFx& x = fx_[i];
    if (!a.in[i] || x.on.target == 0.f) continue;
    for (const Slot& sl : x.s)
      if (sl.fx && sl.en.target > 0.f && sl.mix.target > 0.f) due = std::max(due, sl.fx->echoDue());
  }
  return due;
}

bool Mixer::passes(const Slot& sl) {
  const auto clear = [](const Effect* e) { return !e || e->transparent(); };
  return clear(sl.fx) && (!sl.fading || clear(sl.old));
}

void Mixer::passSlot(Slot& sl, int n) {
  advance(sl.mix, n);
  advance(sl.en, n);
  advance(sl.align, n);
  if (!sl.fading) return;
  advance(sl.xf, n);
  if (sl.xf.left > 0) return;
  retire(sl.old);
  sl.old = nullptr;
  sl.fading = false;
}

float Mixer::fxLoad(int i, int slot) const {
  return validSlot(i, slot) && ctlFx_[i][slot] ? ctlFx_[i][slot]->load() : 0.f;
}

void Mixer::closeLoads(double windowNs) {
  for (InsertFx& x : fx_)
    for (Slot& sl : x.s)
      if (sl.fx) sl.fx->closeLoad(windowNs);
}

void Mixer::processSlots(int i, int n) {
  InsertFx& x = fx_[i];
  float* L = busL(i);
  float* R = busR(i);
  x.skipped = false;
  float inPk = 0.f;
  for (int f = 0; f < n; ++f) inPk = std::max(inPk, std::max(std::fabs(L[f]), std::fabs(R[f])));
  bool calm = inPk <= kStill;  // what goes into the next slot
  if (x.on.cur == 0.f && x.on.left == 0) {  // switch off: bit-exact bypass
    x.quiet = inPk == 0.f;
    x.peak = inPk;
    for (Slot& sl : x.s) sl.still = calm;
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
  LoadMeter* const load = load_ ? load_->detail() : nullptr;
  const auto process = [&](Effect* e, float* l, float* r) {
    const int64_t t0 = load ? load->now() : 0;
    e->process(l, r, n);
    if (load) e->addLoad(load->now() - t0);
  };
  const auto silentNow = [&] {  // over at the first frame that sounds
    for (int f = 0; f < n; ++f)
      if (!(std::fabs(L[f]) <= kStill && std::fabs(R[f]) <= kStill)) return false;
    return true;
  };
  for (Slot& sl : x.s) {
    if (!sl.fx && !sl.fading) continue;
    if (sl.en.cur == 0.f && sl.en.left == 0) {  // disabled: bit-exact bypass
      sl.still = calm;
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
    if (ScopePoint* p = sl.fx ? sl.fx->scopePoint() : nullptr)
      if (ScopeTap* t = liveTap(*p, n)) t->write(L, R, n);
    if (passes(sl)) {
      sl.still = calm;
      passSlot(sl, n);
      continue;
    }
    const bool calmIn = calm;
    std::memcpy(alignL_.data(), L, bytes);
    std::memcpy(alignR_.data(), R, bytes);
    if (!sl.fading && sl.en.left == 0 && sl.mix.left == 0 && sl.mix.cur == 1.f) {
      process(sl.fx, L, R);
      sl.fx->alignDry(alignL_.data(), alignR_.data(), n);  // keeps its state warm
      sl.align.init(1.f);  // the dry path is silent
      calm = silentNow();
      sl.still = calmIn && calm;
      continue;
    }
    std::memcpy(dryL_.data(), L, bytes);
    std::memcpy(dryR_.data(), R, bytes);
    if (sl.fx) {
      process(sl.fx, L, R);
      sl.fx->alignDry(alignL_.data(), alignR_.data(), n);
    }
    sl.still = calmIn && silentNow();  // the effect itself, however little of it is mixed in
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
    calm = silentNow();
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
  x.peak = std::max(inPk, outPk);
}

void Mixer::automateVolume(int i, float v, int frames) {
  if (!validInsert(i) || !(v >= 0.f && v <= 1.25f)) return;
  params_[i].vol.automate(v);
  insAuto_[static_cast<size_t>(i)] = true;
  st_[i].vol.set(v, still_[static_cast<size_t>(i)] ? 1 : std::max(1, frames));
}
void Mixer::automatePan(int i, float p, int frames) {
  if (!validInsert(i) || !(p >= -1.f && p <= 1.f)) return;
  params_[i].pan.automate(p);
  insAuto_[static_cast<size_t>(i)] = true;
  st_[i].pan.set(p, still_[static_cast<size_t>(i)] ? 1 : std::max(1, frames));
}
void Mixer::automateSend(int src, int dst, float level, int frames) {
  if (!validSend(src, dst) || !(level >= 0.f && level <= 1.25f)) return;
  if (!rt_->link[src][dst] || rt_->sc[src][dst]) return;  // no audio send
  sendLevel(src, dst).automate(level);
  sendAuto_[static_cast<size_t>(src)] = true;
  link(src, dst).g.set(level, still_[static_cast<size_t>(src)] ? 1 : std::max(1, frames));
}
void Mixer::automateFxParam(int i, int slot, int param, float v01, int frames) {
  if (!validSlot(i, slot) || !(v01 >= 0.f && v01 <= 1.f)) return;
  Effect* e = fx_[i].s[slot].fx;
  if (e && param >= 0 && param < e->paramCount())
    e->setParamAutomated(param, v01, landing_ && fx_[i].s[slot].lands ? 1 : frames);
}
bool Mixer::still(int i) const {
  if (fx_[i].peak > kStill) return false;
  if (const DelayLine* d = delay_[i].load(std::memory_order_acquire); d && std::min(d->quietPost, d->quietPre) < d->cap)
    return false;
  return std::none_of(fx_[i].s.begin(), fx_[i].s.end(), [](const Slot& sl) {
    return sl.fading || (sl.fx && sl.en.cur != 0.f && sl.fx->echoDue() > 0);
  });
}
bool Mixer::slotStill(int i, int slot) const {
  const InsertFx& x = fx_[i];
  const Slot& sl = x.s[static_cast<size_t>(slot)];
  return (x.skipped || sl.still) && !sl.fading && !(sl.fx && sl.en.cur != 0.f && sl.fx->echoDue() > 0);
}
void Mixer::releaseAutomation(bool rest) {
  landing_ = rest;
  for (int i = 0; i < kInserts; ++i) {
    params_[i].vol.release();
    params_[i].pan.release();
    const bool still = still_[static_cast<size_t>(i)] = rest && this->still(i);
    for (int k = 0; k < kSlots; ++k) {
      Slot& sl = fx_[i].s[static_cast<size_t>(k)];
      if (!sl.fx) continue;
      sl.lands = rest && slotStill(i, k);
      sl.fx->releaseAutomation(sl.lands);
    }
    if (std::exchange(insAuto_[static_cast<size_t>(i)], false) && still) {
      st_[i].vol.init(params_[i].vol.get());
      st_[i].pan.init(params_[i].pan.get());
    }
    if (!std::exchange(sendAuto_[static_cast<size_t>(i)], false)) continue;
    for (int d = 0; d < kInserts; ++d) {
      sendLevel(i, d).release();
      if (still && rt_->link[i][d] && !rt_->sc[i][d]) link(i, d).g.init(sendLevel(i, d).get());
    }
  }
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
  bands_[i][band].freq = freqHz;
  bands_[i][band].gain = gainDb;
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
      const bool def = b.q == kDefaultQ[k];  // exactly the formula without a Q
      m.c[k] = k == 0   ? biquad::lowShelf(f * kShelfCorner, g, rate, def ? 0.0 : b.q)
               : k == 1 ? biquad::peak(f, g, def ? kPeakQ : b.q, rate)
                        : biquad::highShelf(f / kShelfCorner, g, rate, def ? 0.0 : b.q);
    }
    if (!eqQ_->push(m)) return;  // full: retried on the next setEq
    eqDirty_[i] = false;
  }
}

int Mixer::setEqQ(int i, int band, float q) {
  if (!validInsert(i) || band < 0 || band >= kBands || !(q >= 0.3f && q <= 8.f)) return -1;
  // A default that lost digits on its way through a file is still the default.
  bands_[i][band].q = std::fabs(q - kDefaultQ[band]) <= 5e-4f ? kDefaultQ[band] : q;
  if (bands_[i][band].gain != 0.f) eqDirty_[i] = true;
  flushEq();
  return 0;
}

float Mixer::eqDefaultQ(int band) { return band >= 0 && band < kBands ? kDefaultQ[band] : 0.f; }

int Mixer::setDelay(int i, float ms) {
  if (!validInsert(i) || !(ms >= 0.f && ms <= kMaxDelayMs)) return -1;
  const auto samples = [&](double v) { return static_cast<int>(std::lround(v * sampleRate_ / 1000.0)); };
  const int d = samples(ms);
  if (d > 0 && !delay_[i].load(std::memory_order_relaxed))
    delay_[i].store(new DelayLine(samples(kMaxDelayMs)), std::memory_order_release);
  params_[i].delay.store(d, std::memory_order_release);
  return 0;
}

int Mixer::peaks(float* out) {
  if (!out) return -1;
  for (int k = 0; k < kInserts * 2; ++k) out[k] = peak_[k].exchange(0.f);
  return 0;
}

void Mixer::clear(int) {
  for (int i = 0; i < kInserts; ++i) {
    if (busTo_[i] == 0) continue;
    std::memset(busL(i), 0, sizeof(float) * static_cast<size_t>(busTo_[i]));
    std::memset(busR(i), 0, sizeof(float) * static_cast<size_t>(busTo_[i]));
    busTo_[i] = 0;
  }
}

// Nothing goes in, nothing is left to ring and no ramp is running: the block
// would come out silent and change no state, so skipping it changes nothing.
// An effect may have a free-running LFO: an insert with one is never idle.
bool Mixer::idle(int i, int n) {
  if (!idleSkip_ || i == 0 || n < 1) return false;
  const State& s = st_[i];
  if (s.vol.left > 0 || s.pan.left > 0 || s.sep.left > 0 || s.phase.left > 0 || s.swap.left > 0 || s.gate.left > 0)
    return false;
  InsertFx& x = fx_[i];
  if (x.on.left > 0) return false;
  bool clear = false;  // a transparent effect sits in some slot
  if (!x.empty && x.on.cur != 0.f) {
    bool any = false;
    for (const Slot& sl : x.s) {
      if (!sl.fx && !sl.fading) continue;
      any = true;
      if (passes(sl)) clear = true;
      else if (sl.fading || sl.en.left > 0 || sl.en.cur != 0.f) return false;
    }
    x.empty = !any;
  }
  if (const DelayLine* d = delay_[i].load(std::memory_order_acquire); d && d->zeros < d->cap) return false;
  for (int k = 0; k < kBands; ++k)
    if (s.on[k])
      for (const BiquadState& b : s.s[k])
        if (b.z1 != 0.0 || b.z2 != 0.0) return false;
  if (!silent(busL(i), n) || !silent(busR(i), n)) return false;
  if (clear)
    for (Slot& sl : x.s) {
      if ((!sl.fx && !sl.fading) || !passes(sl)) continue;
      if (ScopePoint* p = sl.fx && (sl.en.cur != 0.f || sl.en.left > 0) ? sl.fx->scopePoint() : nullptr)
        if (ScopeTap* t = liveTap(*p, n)) t->writeSilence(n);
      passSlot(sl, n);
    }
  x.quiet = true;
  x.peak = 0.f;
  x.skipped = true;
  ++idleSkipped_;
  return true;
}

// Writes the block (L/R post-fader, preL_/preR_) into the line and replaces it
// by the delayed one. A change of delay crossfades over 10 ms; one that comes
// meanwhile waits for its end. Decided per frame: independent of the block size.
void Mixer::processDelay(DelayLine& d, int target, bool sounding, int n, float* L, float* R) {
  if (d.fresh) {
    d.fresh = false;
    d.fill.init(1.f);
    if (sounding && !snap_) {  // starts in the middle of a sound: fade it in
      d.fill.init(0.f);
      d.fill.set(1.f, fade_);
      d.zeros = 0;
    }
  }
  float* const buf = d.buf.data();
  for (int f = 0; f < n; ++f) {
    if (d.zeros >= d.cap) {  // empty: nothing to crossfade
      d.cur = target;
      d.xf.init(1.f);
      d.fill.init(1.f);
    } else if (d.xf.left == 0 && d.cur != target) {
      d.old = d.cur;
      d.cur = target;
      d.xf.init(0.f);
      d.xf.set(1.f, fade_);
    }
    const float in[4] = {L[f], R[f], preL_[f], preR_[f]};
    const float g = d.fill.next();
    float* const at = buf + static_cast<size_t>(d.w) * 4;
    for (int c = 0; c < 4; ++c) at[c] = in[c] * g;
    const bool zero = in[0] == 0.f && in[1] == 0.f && in[2] == 0.f && in[3] == 0.f;
    d.zeros = zero ? std::min(d.zeros + 1, d.cap) : 0;
    const auto loud = [&](int c) { return std::fabs(in[c]) >= Effect::kAudible || std::fabs(in[c + 1]) >= Effect::kAudible; };
    d.quietPost = loud(0) ? 0 : std::min(d.quietPost + 1, d.cap);
    d.quietPre = loud(2) ? 0 : std::min(d.quietPre + 1, d.cap);
    const auto read = [&](int delay) -> const float* {
      if (delay == 0) return in;
      const int k = d.w - delay;
      return buf + static_cast<size_t>(k < 0 ? k + d.cap : k) * 4;
    };
    const float* const a = read(d.cur);
    float y[4] = {a[0], a[1], a[2], a[3]};
    if (d.xf.left > 0) {
      const float v = d.xf.next();
      if (v < 1.f) {
        const float w = v * v * (3.f - 2.f * v);
        const float* const b = read(d.old);
        for (int c = 0; c < 4; ++c) y[c] = b[c] + (y[c] - b[c]) * w;
      }
    }
    L[f] = y[0];
    R[f] = y[1];
    preL_[f] = y[2];
    preR_[f] = y[3];
    if (++d.w == d.cap) d.w = 0;
  }
}

bool Mixer::processInsert(int i, int n, float gateTarget, bool pre) {
  Params& p = params_[i];
  State& s = st_[i];
  glide(s.vol, p.vol.get());
  glide(s.pan, p.pan.get());
  glide(s.sep, p.sep.load(std::memory_order_acquire));
  glide(s.phase, p.phase.load(std::memory_order_acquire) ? -1.f : 1.f);
  glide(s.swap, p.swap.load(std::memory_order_acquire) ? 1.f : 0.f);
  glide(s.gate, gateTarget);
  if (idle(i, n)) {
    if (ScopeTap* t = liveTap(scope_[i], n)) t->writeSilence(n);
    return false;
  }
  busTo_[i] = std::max(busTo_[i], n);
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
  const bool sounding = !fx_[i].quiet;  // in the last block
  processSlots(i, n);
  DelayLine* const line = delay_[i].load(std::memory_order_acquire);
  pre = pre || line;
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
    // The mute acts after a delay line: at once, on what is inside too.
    const float gate = line ? 1.f : s.gate.next();
    const float g = s.vol.next() * gate;
    l = sl * g * (pan > 0.f ? 1.f - pan : 1.f);
    r = sr * g * (pan < 0.f ? 1.f + pan : 1.f);
    const bool bad = !std::isfinite(l) || !std::isfinite(r);
    if (pre) {
      preL_[f] = bad ? 0.f : sl * gate;
      preR_[f] = bad ? 0.f : sr * gate;
    }
    if (bad) {
      l = r = 0.f;
      for (auto& st : s.s) st[0] = st[1] = BiquadState{};
    }
    L[f] = l;
    R[f] = r;
    pl = std::max(pl, std::fabs(l));
    pr = std::max(pr, std::fabs(r));
  }
  if (line) {
    processDelay(*line, p.delay.load(std::memory_order_acquire), sounding, n, L, R);
    pl = pr = 0.f;
    for (int f = 0; f < n; ++f) {
      const float g = s.gate.next();
      L[f] *= g;
      R[f] *= g;
      preL_[f] *= g;
      preR_[f] *= g;
      pl = std::max(pl, std::fabs(L[f]));
      pr = std::max(pr, std::fabs(R[f]));
    }
  }
  if (i != 0) {
    if (meters_) {
      atomicMax(peak_[i * 2], pl);
      atomicMax(peak_[i * 2 + 1], pr);
    }
    if (ScopeTap* t = liveTap(scope_[i], n)) t->write(L, R, n);
  }
  return true;
}

void Mixer::drainEq() {
  EqMsg m;
  while (eqQ_->pop(m)) {
    State& s = st_[m.insert];
    for (int k = 0; k < kBands; ++k) {
      if (m.on[k] && !s.on[k]) s.s[k][0] = s.s[k][1] = BiquadState{};
      s.on[k] = m.on[k];
      s.c[k] = m.c[k];
    }
  }
}

void Mixer::process(int n, float masterVolume, const float* extraL, const float* extraR,
                    float* out, float* peakL, float* peakR) {
  drainFx();
  drainEq();
  const Routing& rt = *rt_;
  for (int i = 0; i < kInserts; ++i) {
    if (scTo_[i] == 0) continue;
    std::memset(scL(i), 0, sizeof(float) * static_cast<size_t>(scTo_[i]));
    std::memset(scR(i), 0, sizeof(float) * static_cast<size_t>(scTo_[i]));
    scTo_[i] = 0;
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
        for (int j = 0; j < nDst_[s]; ++j)
          if (const int d = dst_[s][j]; rt.link[s][d] && !rt.sc[s][d]) down_[d] = true;
    }
    for (int k = kInserts - 2; k >= 0; --k) {
      const int s = rt.order[k];
      for (int j = 0; j < nDst_[s]; ++j)
        if (const int d = dst_[s][j]; rt.link[s][d] && !rt.sc[s][d] && up_[d]) up_[s] = true;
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
  LoadMeter* const load = load_ ? load_->detail() : nullptr;
  for (int k = 0; k < kInserts - 1; ++k) {
    const int i = rt.order[k];
    const int64_t t0 = load ? load->now() : 0;
    bool pre = false;
    for (int j = 0; j < nDst_[i]; ++j) {
      const int d = dst_[i][j];
      Link& ln = link(i, d);
      if (d != 0 && rt.link[i][d]) {  // a removed link fades out where it was tapped
        const float t = rt.pre[i][d] ? 1.f : 0.f;
        if (ln.g.cur == 0.f && ln.g.left == 0 && ln.sc.cur == 0.f && ln.sc.left == 0) ln.pre.init(t);
        else glide(ln.pre, t);
      }
      const bool sc = d != 0 && rt.sc[i][d];
      glide(ln.sc, sc ? 1.f : 0.f);
      glide(ln.g, d == 0 ? (rt.toMaster[i] ? 1.f : 0.f) : rt.link[i][d] && !sc ? sendLevel(i, d).get() : 0.f);
      pre = pre || ln.pre.cur != 0.f || ln.pre.left > 0;
    }
    Ramp& sg = soloG_[i];
    glide(sg, soloFor(i));
    const bool active = processInsert(i, n, gateFor(i), pre);
    done_[i] = true;
    if (!active) {  // adds nothing; its ramps go on
      advance(sg, n);
      for (int j = 0; j < nDst_[i]; ++j) {
        Link& ln = link(i, dst_[i][j]);
        advance(ln.g, n);
        advance(ln.sc, n);
        advance(ln.pre, n);
      }
      continue;
    }
    float* L = busL(i);
    float* R = busR(i);
    for (int sc = 1; sc >= 0; --sc) {
      if (!sc && (sg.left > 0 || sg.cur != 1.f))
        for (int f = 0; f < n; ++f) {
          const float v = sg.next();
          L[f] *= v;
          R[f] *= v;
          if (pre) {
            preL_[f] *= v;
            preR_[f] *= v;
          }
        }
      for (int j = 0; j < nDst_[i]; ++j) {
        const int d = dst_[i][j];
        Link& ln = link(i, d);
        Ramp& g = sc ? ln.sc : ln.g;
        if (g.cur == 0.f && g.left == 0) continue;
        if (d != 0 && done_[d]) {  // cannot happen with the stable order; stay safe
          g.init(g.target);
          continue;
        }
        float* DL = sc ? scL(d) : busL(d);
        float* DR = sc ? scR(d) : busR(d);
        if (sc) scTo_[d] = std::max(scTo_[d], n);
        else busTo_[d] = std::max(busTo_[d], n);
        Ramp tap = ln.pre;  // both passes may run: advanced after them
        if (tap.left > 0) {
          for (int f = 0; f < n; ++f) {
            const float v = g.next(), w = tap.next();
            DL[f] += (L[f] + (preL_[f] - L[f]) * w) * v;
            DR[f] += (R[f] + (preR_[f] - R[f]) * w) * v;
          }
          continue;
        }
        const float* SL = tap.cur != 0.f ? preL_.data() : L;
        const float* SR = tap.cur != 0.f ? preR_.data() : R;
        if (g.left == 0) {
          const float v = g.cur;
          for (int f = 0; f < n; ++f) {
            DL[f] += SL[f] * v;
            DR[f] += SR[f] * v;
          }
        } else {
          for (int f = 0; f < n; ++f) {
            const float v = g.next();
            DL[f] += SL[f] * v;
            DR[f] += SR[f] * v;
          }
        }
      }
    }
    for (int j = 0; j < nDst_[i]; ++j) advance(link(i, dst_[i][j]).pre, n);
    if (load) load->addInsert(i, load->now() - t0);
  }
  const int64_t t0 = load ? load->now() : 0;
  processInsert(0, n, params_[0].mute.load(std::memory_order_acquire) ? 0.f : 1.f, false);
  snap_ = false;
  still_.fill(false);
  landing_ = false;

  float pl = 0.f, pr = 0.f;
  const float master = masterVolume;
  for (int f = 0; f < n; ++f) {
    if (masterLeft_ > 0) {
      masterVolume = master + (masterFrom_ - master) * static_cast<float>(masterLeft_) / static_cast<float>(masterTotal_);
      if (--masterLeft_ == 0) masterFrom_ = master;
    } else {
      masterVolume = master;
    }
    const float l = std::isfinite(ML[f]) ? ML[f] * masterVolume : 0.f;
    const float r = std::isfinite(MR[f]) ? MR[f] * masterVolume : 0.f;
    out[f * 2] = l;
    out[f * 2 + 1] = r;
    pl = std::max(pl, std::fabs(l));
    pr = std::max(pr, std::fabs(r));
  }
  if (ScopeTap* t = liveTap(scope_[0], n)) t->writeInterleaved(out, n);
  if (meters_) {
    atomicMax(peak_[0], pl);
    atomicMax(peak_[1], pr);
  }
  if (load) load->addInsert(0, load->now() - t0);
  clock_.store(clock_.load(std::memory_order_relaxed) + n, std::memory_order_release);
  if (peakL) *peakL = pl;
  if (peakR) *peakR = pr;
}

}  // namespace musian
