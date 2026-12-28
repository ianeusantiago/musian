#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <vector>

#include "core/auto_value.h"
#include "core/biquad.h"
#include "core/load_meter.h"
#include "core/scope_source.h"
#include "core/spsc_queue.h"

namespace musian {

class Effect;

// Sets FTZ/DAZ for the current scope on x86 (restored on exit); no-op elsewhere.
class ScopedFlushDenormals {
 public:
  ScopedFlushDenormals();
  ~ScopedFlushDenormals();
  ScopedFlushDenormals(const ScopedFlushDenormals&) = delete;
  ScopedFlushDenormals& operator=(const ScopedFlushDenormals&) = delete;

 private:
  unsigned old_ = 0;
};

// FL-style mixer: insert 0 = Master, 1..64 = inserts that all feed Master.
// Sources add into busL/busR(i); process() runs the inserts and writes the
// interleaved output. Control setters (one control thread) publish through
// atomics and an SPSC queue (EQ coefficients); process() is real-time safe.
class Mixer {
 public:
  static constexpr int kInserts = 65;
  static_assert(kInserts == LoadMeter::kInserts);
  static constexpr int kMaxBlock = 4096;
  static constexpr int kBands = 3;
  static constexpr float kMaxDelayMs = 500.f;
  static constexpr int kSlots = 10;  // effect slots per insert (after EQ, before fader)

  // A gain at or under this (-120 dB) counts as closed.
  static constexpr float kClosed = 1e-6f;

  explicit Mixer(int sampleRate);
  ~Mixer();  // the audio thread must be stopped
  Mixer(const Mixer&) = delete;
  Mixer& operator=(const Mixer&) = delete;

  // Control thread. 0 ok, -1 invalid insert or value.
  int setVolume(int i, float v);  // 0..1.25
  int setPan(int i, float p);     // -1..1
  int setMute(int i, bool m);
  int setSolo(int i, bool s);
  int setStereoSep(int i, float s);  // -1..1
  int setPhaseInvert(int i, bool on);
  int setSwap(int i, bool on);
  int setEq(int i, int band, float freqHz, float gainDb);  // 20..20000 Hz, -18..18 dB
  // Width of an EQ band: Q 0.3..8. The shelves stay shelves (their Q sets how
  // steep, and past 0.71 how resonant, the corner is). Defaults: eqDefaultQ().
  int setEqQ(int i, int band, float q);
  static float eqDefaultQ(int band);
  // Track delay 0..500 ms (whole samples), after the fader and before the
  // sends and Master; a change crossfades over 10 ms.
  int setDelay(int i, float ms);
  int peaks(float* out);  // kInserts*2 (L,R), resets
  // Master's fader (0 when muted), for what joins after its effects.
  float masterLevel() const { return params_[0].mute.load(std::memory_order_acquire) ? 0.f : params_[0].vol.get(); }
  void setMetersEnabled(bool on) { meters_ = on; }  // renderer thread; taps too
  // Signal taps for the visualizers (control thread). slot -1 = what the
  // insert puts out, where its meter is (Master: after the master volume);
  // else the input of the Visualizador in that slot, which keeps its tap when
  // it is moved and drops it with the effect. Watchers are counted.
  // 0 ok, -1 nothing to watch there / not watched, -2 too many watched.
  // quiesce() waits until no process() that began before the call still runs.
  static constexpr int kMaxInsertTaps = 4, kMaxFxTaps = 8;
  int watchScope(int i, int slot, bool on, const std::function<void()>& quiesce);
  ScopeSource* scopeSource(int i, int slot);  // null = not watched
  // False when the renderer went on for a quarter of a second without writing
  // it: the effect is bypassed or an export ran.
  bool scopeFed(const ScopeSource& s) const {
    return s.tap.head() > 0 && clock_.load(std::memory_order_acquire) - s.tap.clock() < sampleRate_ / 4;
  }
  // Cost of inserts and effects, measured while m's detail is on (renderer).
  void setLoadMeter(LoadMeter* m) { load_ = m; }  // before the first render
  void closeLoads(double windowNs);  // renderer: LoadMeter::begin() / end() said so
  float fxLoad(int i, int slot) const;  // control thread; 0 = empty slot
  // Effect slots (control thread). type 0 none .. 6 (see fx/fx_factory.h);
  // param/mix in 0..1. -1 on bad args, an empty slot (param) or a full queue.
  int setFx(int i, int slot, int type);
  int setFxParam(int i, int slot, int param, float v01);
  int setFxMix(int i, int slot, float mix);
  int setFxEnabled(int i, int slot, bool on);
  int setSlotsEnabled(int i, bool on);
  int moveFx(int i, int from, int to);
  int fxParamCountAt(int i, int slot) const;
  const Effect* audioFxForTest(int i, int slot) const { return validSlot(i, slot) ? fx_[i].s[slot].fx : nullptr; }  // control thread: -1 bad/empty slot  // the slot moves to `to`, others shift
  void setTempo(double bpm);            // forwarded to every effect (delay sync)
  // Audio thread: local tempo of a tempo map for the following process() calls
  // (0 = none: the setTempo() value applies).
  void setRenderTempo(double bpm);
  // Routing (control thread). src 1..64, dst 1..64 (src != dst); level 0..1.25,
  // < 0 removes the link. A sidechain link carries no audio: it adds the
  // source's post-fader signal to dst's sidechain buffer. -1 on bad args or if
  // the link would close a cycle (sends and sidechain links together).
  int setSend(int src, int dst, float level, bool sidechain);
  // Taps an existing link (audio or sidechain) before the source's fader and
  // pan; mute still gates it. New links are post-fader. -1 without a link.
  int setSendPre(int src, int dst, bool pre);
  int setToMaster(int i, bool on);  // 1..kInserts-1, default on
  static bool validSend(int src, int dst) {
    return src >= 1 && src < kInserts && dst >= 1 && dst < kInserts && src != dst;
  }
  static bool validInsert(int i) { return i >= 0 && i < kInserts; }

  // Audio thread.
  float* busL(int i) { return bus_.data() + static_cast<size_t>(i) * 2 * kMaxBlock; }
  float* busR(int i) { return busL(i) + kMaxBlock; }
  void clear(int n);
  // Automation writes (audio thread): the value is stored like a control set
  // (so the knob reads it) and reached by a linear ramp over `frames`
  // instead of the 10 ms ramp. A later control set wins until the next write.
  void automateVolume(int i, float v, int frames);
  void automatePan(int i, float p, int frames);
  // Applies queued effect set/move/clear messages and the latest routing now
  // (audio thread).
  void drainFx();
  // Level of an audio send; ignored while the link does not exist.
  void automateSend(int src, int dst, float level, int frames);
  void automateFxParam(int i, int slot, int param, float v01, int frames);
  // Clears effect tails, delay lines and EQ filter state (export start/end).
  void resetTails();
  // Every automated value goes back to its knob, over the usual ramps; with
  // `rest` at once where nothing sounds, so that the next note begins there.
  void releaseAutomation(bool rest);
  static constexpr float kStill = 1e-10f;  // -200 dB: filters stop at such a rest, not at zero
  bool still(int i) const;  // silent, and nothing in it is still to come
  bool slotStill(int i, int slot) const;  // the same of one effect, whatever rings around it
  bool masterSilent() const { return fx_[0].peak <= kStill; }  // the last block, at Master
  // Audio thread: the next process() goes from this master volume to its own,
  // in what is left of `total` frames.
  void rampMaster(float from, int left, int total) {
    masterFrom_ = from;
    masterLeft_ = left;
    masterTotal_ = total;
  }
  // Export begin / end (sole renderer, no control thread writing): automated
  // values go back to their knobs and the next process() starts with every
  // ramp settled at its target, so an export does not depend on what played
  // before; then the live values return. Call resetTails() after either.
  void beginExport();
  void endExport();
  // Inserts whose audio reaches the output now: not muted, turned down or
  // soloed away, with an open route to Master (renderer).
  std::array<bool, kInserts> audibleInserts() const;
  // Longest Effect::echoDue() among the effects on those inserts, or wait for
  // the sound inside a track delay (renderer).
  int echoDue() const;
  // extraL/R (may be null) join Master after the solo gate (e.g. metronome).
  void process(int n, float masterVolume, const float* extraL, const float* extraR, float* out,
               float* peakL, float* peakR);

  void setIdleSkipForTest(bool on) { idleSkip_ = on; }
  int64_t idleSkippedForTest() const { return idleSkipped_; }  // inserts skipped so far

 private:
  bool idleSkip_ = true;       // renderer
  int64_t idleSkipped_ = 0;    // renderer
  struct Ramp {
    float cur = 0, target = 0, inc = 0;
    int left = 0;
    void init(float v) {
      cur = target = v;
      left = 0;
    }
    void set(float t, int frames) {
      if (t == target) return;
      target = t;
      left = frames;
      inc = (target - cur) / static_cast<float>(frames);
    }
    float next() {
      if (left > 0 && --left == 0) cur = target;
      else if (left > 0) cur += inc;
      return cur;
    }
  };
  struct Params {
    AutoValue vol{1.f}, pan{0.f};
    std::atomic<float> sep{0.f};
    std::atomic<bool> mute{false}, solo{false}, phase{false}, swap{false};
    std::atomic<int> delay{0};  // samples
  };
  struct EqMsg {
    int insert = 0;
    std::array<BiquadCoeffs, kBands> c{};
    std::array<bool, kBands> on{};
  };
  struct State {
    Ramp vol, pan, gate, sep, phase, swap;
    std::array<BiquadCoeffs, kBands> c{};
    std::array<bool, kBands> on{};
    BiquadState s[kBands][2];
  };
  struct Band {
    float freq, gain, q;
  };

  // Immutable routing snapshot, built on the control thread.
  struct Routing {
    bool toMaster[kInserts]{};
    bool sc[kInserts][kInserts]{};    // [src][dst] sidechain link
    bool link[kInserts][kInserts]{};  // [src][dst] any link (dst 1..64)
    bool pre[kInserts][kInserts]{};   // [src][dst] the link taps before the fader
    int order[kInserts - 1]{};        // inserts 1..64, sources before destinations
  };
  // Audio-thread gains of one link: audio, sidechain, 0 post .. 1 pre-fader.
  struct Link {
    Ramp g, sc, pre;
  };
  // Track delay (audio thread; allocated once on the control thread). Holds
  // the post-fader and the pre-fader signal. Keeps running at 0 ms, so a
  // later change has something to crossfade to.
  struct DelayLine {
    explicit DelayLine(int maxDelay)
        : buf(static_cast<size_t>(maxDelay + 1) * 4, 0.f), cap(maxDelay + 1), zeros(cap), quietPost(cap), quietPre(cap) {}
    std::vector<float> buf;  // frames of post L, R, pre L, R
    int cap;
    int w = 0;             // next frame to write
    int cur = 0, old = 0;  // delay now, and the one fading out
    Ramp xf, fill;         // crossfade old -> cur; fade-in of what is written
    bool fresh = true;     // never processed
    int zeros;             // silent frames written last (cap = the line is empty)
    int quietPost, quietPre;  // frames since an audible one was written
  };
  struct FxMsg {
    enum Op : int { Set, Mix, Enable, SlotsOn, Move } op = Set;
    int insert = 0, a = 0, b = 0;
    float v = 0;
    Effect* fx = nullptr;
  };
  struct Slot {
    Effect* fx = nullptr;
    Effect* old = nullptr;  // previous effect, crossfading out
    bool fading = false, needReset = false;
    bool still = true;    // the last block was silent in and out of the effect
    bool lands = false;   // see landing_
    Ramp xf, mix, en;
    Ramp align;  // dry path: 1 = Effect::alignDry() (wet audible), 0 = untouched input
  };
  struct InsertFx {
    std::array<Slot, kSlots> s;
    Ramp on;
    bool needReset = false;
    bool quiet = true;  // last block was silent in and out: edits snap
    float peak = 0.f;   // of the last block, in or out
    bool skipped = true;  // last block was idle: every slot is still
    bool empty = false;  // no effect in any slot (found while idle)
  };
  // Room for a whole project sent before the first render.
  static constexpr int kFxQueue = 4096;
  static constexpr int kEqQueue = 1024;

  void flushEq();  // control thread: retry queued EQ updates
  void drainEq();        // audio thread
  void adoptRouting();   // audio thread
  // False if the insert was idle: silent in and out, nothing left to ring.
  // With `pre` its pre-fader signal is left in preL_/preR_.
  bool processInsert(int i, int n, float gateTarget, bool pre);
  bool idle(int i, int n);
  void processDelay(DelayLine& d, int target, bool sounding, int n, float* L, float* R);
  struct Reach {  // what the output hears: an insert's input, its outputs
    std::array<bool, kInserts> in{}, post{}, pre{};
  };
  Reach reach() const;
  static void advance(Ramp& r, int n) {
    for (; n > 0 && r.left > 0; --n) r.next();
  }
  Link& link(int s, int d) { return links_[static_cast<size_t>(s) * kInserts + static_cast<size_t>(d)]; }
  const Link& link(int s, int d) const { return links_[static_cast<size_t>(s) * kInserts + static_cast<size_t>(d)]; }
  AutoValue& sendLevel(int s, int d) { return sendLv_[static_cast<size_t>(s) * kInserts + static_cast<size_t>(d)]; }
  void processSlots(int i, int n);
  static bool passes(const Slot& sl);  // the slot leaves the sound as it is
  void passSlot(Slot& sl, int n);      // its ramps go on
  ScopePoint* scopePoint(int i, int slot);  // control thread
  // Renderer: the tap to write the block's n frames to, or null.
  ScopeTap* liveTap(const ScopePoint& p, int n) const {
    ScopeTap* t = meters_ ? p.tap.load(std::memory_order_seq_cst) : nullptr;
    if (t) t->at(clock_.load(std::memory_order_relaxed), n);
    return t;
  }
  void glide(Ramp& r, float target) {
    if (snap_) r.init(target);
    else r.set(target, fade_);
  }
  void applyFx(const FxMsg& m);  // audio thread
  void retire(Effect* e);        // audio thread
  void updateAlign(Slot& sl, bool snap);  // audio thread, after a mix/enable edit
  void collectFx();              // control thread: delete retired effects
  void publishRouting();  // control thread
  void collectRouting();  // control thread: delete retired snapshots
  bool reaches(int from, int to) const;  // control thread, over ctl links
  float* scL(int i) { return sc_.data() + static_cast<size_t>(i) * 2 * kMaxBlock; }
  float* scR(int i) { return scL(i) + kMaxBlock; }
  bool validSlot(int i, int s) const { return validInsert(i) && s >= 0 && s < kSlots; }

  int sampleRate_;
  int fade_;
  bool snap_ = false;  // the next process() starts with settled ramps
  std::vector<float> bus_;
  std::array<Params, kInserts> params_;
  std::array<State, kInserts> st_;
  Ramp direct_;  // sources routed straight to Master (solo gate)
  std::array<std::atomic<float>, kInserts * 2> peak_{};
  bool meters_ = true;
  std::atomic<int64_t> clock_{0};  // frames rendered, exports too (written by the renderer)
  LoadMeter* load_ = nullptr;
  std::array<ScopePoint, kInserts> scope_;
  std::unique_ptr<SpscQueue<EqMsg, kEqQueue>> eqQ_;
  // Control-thread EQ state.
  std::array<std::array<Band, kBands>, kInserts> bands_{};
  std::array<bool, kInserts> eqDirty_{};
  // Effects: audio-thread state, queues, control-thread mirror.
  std::array<InsertFx, kInserts> fx_;
  std::vector<float> dryL_, dryR_, oldL_, oldR_, chainL_, chainR_;
  std::vector<float> alignL_, alignR_, alignOldL_, alignOldR_;  // dry copies after alignDry()
  std::unique_ptr<SpscQueue<FxMsg, kFxQueue>> fxQ_;
  std::unique_ptr<SpscQueue<Effect*, kFxQueue>> fxRetireQ_;
  std::array<std::array<Effect*, kSlots>, kInserts> ctlFx_{};
  int fxInFlight_ = 0;  // Set messages whose displaced effect is not yet collected
  double bpm_ = 120.0;
  double renderBpm_ = 0.0;  // audio thread
  // Routing: control mirror, published snapshot, audio-thread ramps.
  std::unique_ptr<Routing> ctlRt_;
  std::atomic<Routing*> pendingRt_{nullptr};
  Routing* rt_ = nullptr;          // audio thread: current
  Routing* rtRetry_ = nullptr;     // audio thread: retire queue was full
  SpscQueue<Routing*, 64> rtRetireQ_;
  std::vector<float> sc_;          // per-insert sidechain buffers (stereo)
  std::vector<Link> links_;        // [src * kInserts + dst]
  float masterFrom_ = 0.f;
  int masterLeft_ = 0, masterTotal_ = 1;
  std::array<bool, kInserts> still_{};     // silent when automation let go in this block: values land at once
  bool landing_ = false;                   // the same for the parameters of each slot that `lands`
  std::array<bool, kInserts> insAuto_{};   // its volume or pan was automated (audio thread)
  std::array<bool, kInserts> sendAuto_{};  // a send of the insert was automated (audio thread)
  std::unique_ptr<AutoValue[]> sendLv_;  // same; level of the audio sends
  // Destinations of each source that may carry a signal: linked, or still
  // fading out when the routing was adopted.
  std::array<std::array<uint8_t, kInserts>, kInserts> dst_{};
  std::array<int, kInserts> nDst_{};
  std::array<std::atomic<DelayLine*>, kInserts> delay_{};
  std::vector<float> preL_, preR_;
  // Frames of a bus / sidechain buffer that may hold sound: the rest is zero.
  std::array<int, kInserts> busTo_{}, scTo_{};
  std::array<Ramp, kInserts> soloG_{};  // solo gate on an insert's audio routes
  std::array<bool, kInserts> done_{}, solo_{}, down_{}, up_{};
};

}  // namespace musian
