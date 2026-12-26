#pragma once

#include "core/tempo_map.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <limits>

namespace musian {

// Channel settings > Misc (FL §11.3) beyond polyphony/cut groups: levels,
// time, arpeggiator, echo / fat mode and tracking. Param ids (and ranges) in
// musian_engine.h (musian_channel_misc_param). Defaults change nothing.
struct ChannelMisc {
  static constexpr int kCount = 28;
  enum Track { kVol = 0, kPan, kModX, kModY };
  // Levels adjustment: relative offsets on the channel's pan/vol/Mod X/Mod Y.
  float levelPan = 0.f, levelVol = 1.f, levelModX = 0.f, levelModY = 0.f;
  // Time: gate (0 off, else note length capped to gate x 1 step), shift
  // (onset delay, fraction of a step), channel swing (steps only).
  float gate = 0.f, shift = 0.f, swing = 0.f;
  // Arpeggiator: 0 off, 1 up, 2 down, 3 up-down, 4 down-up, 5 random.
  int arpDir = 0;
  float arpSpeed = 1.f;  // steps 0.25 (1/64) .. 16 (1 bar)
  float arpGate = 1.f;   // fraction of arpSpeed
  int arpRange = 1;      // octaves 1..4
  int arpChord = 0;      // 0 none, 1 major, 2 minor, 3 sus4, 4 7, 5 m7, 6 maj7, 7 dim, 8 aug
  int arpRepeat = 1;     // 1..8
  // Echo delay / fat mode (time 0).
  int echoCount = 0;         // 0..10
  float echoTime = 3.f;      // steps 0..16
  float echoFeedback = 0.5f; // velocity factor per echo
  float echoPan = 0.f;       // -1..1
  bool echoPingPong = false;
  float echoModX = 0.f;      // -1..1 (sampler)
  int echoPitch = 0;         // semitones per echo -12..12
  // Tracking (-1..1): key relative to C5 (72; +-1 = full range over +-4
  // octaves), velocity (vol: 1 = velocity scales gain, as before).
  std::array<float, 4> keyTrack{0.f, 0.f, 0.f, 0.f};
  std::array<float, 4> velTrack{1.f, 0.f, 0.f, 0.f};

  bool noteFxActive() const { return gate > 0.f || shift > 0.f || arpDir > 0 || echoCount > 0; }
};

// Length of a note whose end is not known yet (a live note, while held).
inline constexpr int64_t kOpenLength = int64_t{1} << 50;
// Live note tags (core/live_notes.h): the note's number, then 4 bits for the
// voice: 0 the note itself, k its echo k. 0 = a sequenced note.
inline constexpr int kLiveEchoBits = 4;

// One note leaving (or travelling inside) the NoteFx stage. `at` is on the
// engine's render clock (frames). Steps keep step = true while they pass
// through unchanged (length 0 = the generator's step default).
struct FxNote {
  int64_t at = 0;
  int pitch = 72;
  float vel = 1.f;
  int64_t len = 0;
  float pan = 0.f, modX = 0.f;  // per-note offsets (+ the echo's)
  float modY = 0.f;
  // Per-note properties (Note, plan 20), copied by the arp and the echo.
  float release = 0.5f, finePitch = 0.f;
  bool porta = false, slide = false;  // slide notes never enter the stage
  int color = 0;
  bool step = false;
  uint32_t live = 0;  // tag of a live note
  uint32_t seq = 0;  // arrival order (stable sort of same-frame events)
};

// Per-channel NoteFx stage: Time -> Arpeggiator -> Echo, scheduled through a
// preallocated ring. Audio thread only (dropped/channel are read elsewhere).
// Frames per 1/16 at a NoteFx clock frame: constant (no map) or the tempo
// map's tempo at the song frame clock + clockToSong.
struct StepClock {
  const TempoMap* map = nullptr;
  double fps = 0.0;
  int64_t clockToSong = 0;
  int sampleRate = 48000;
  double at(int64_t clock) const {
    if (!map) return fps;
    return 15.0 * sampleRate / map->bpmAtStart(clock + clockToSong);
  }
  // Frames after clock frame `base` that lie `steps` 1/16s after `base + rel`
  // (integrated through the map). Relative to a base, so the rounding does not
  // depend on how long the clock has been running.
  double advance(int64_t base, double rel, double steps, double fallback) const {
    if (!map) return rel + fallback;
    const double song = static_cast<double>(base + clockToSong), f = song + rel;
    const double t = map->frameToTick(f > 0.0 ? f : 0.0) + steps * (TempoMap::kPpq / 4.0);
    return map->tickToFrame(t) - song;
  }
};

class NoteFx {
 public:
  static constexpr int kRing = 1024;
  static constexpr int kHeld = 32;
  static constexpr float kSilentVel = 1e-4f;
  static constexpr int64_t kNever = std::numeric_limits<int64_t>::max();

  std::atomic<int> channel{0};  // 0 = free slot
  std::atomic<int> dropped{0};  // events refused by a full ring (or held set)

  void reset();  // pending events, held notes and arp state cleared
  bool idle() const { return nRing_ == 0 && nHeld_ == 0 && !arpOn_; }
  // A note entering the stage (stepFrames = frames per 1/16 now; songPos =
  // song position of the onset, seeds the random arp).
  void input(const ChannelMisc& m, FxNote n, double stepFrames, int64_t songPos);
  // Fires every event due in [clock, clock + n): emit(offset, note) in time
  // order (same frame: arrival order).
  // `scratch` holds kRing events (shared by every slot: one is processed at a time).
  template <class F>
  void process(const ChannelMisc& m, int64_t clock, int n, double stepFrames, FxNote* scratch, F&& emit) {
    StepClock sc;
    sc.fps = stepFrames;
    process(m, clock, n, sc, scratch, emit);
  }
  template <class F>
  void process(const ChannelMisc& m, int64_t clock, int n, const StepClock& sc, FxNote* scratch, F&& emit) {
    runArp(m, clock + n, sc);
    const int due = collect(clock + n, scratch);
    for (int i = 0; i < due; ++i) emit(static_cast<int>(std::max<int64_t>(0, scratch[i].at - clock)), scratch[i]);
  }
  // Clock frame of the next event or arp step (may be past); kNever when idle.
  // Between two calls of process() nothing happens before it, so running the
  // stage frame by frame only where something is due gives one result
  // whatever the block size.
  int64_t nextDue() const { return arpOn_ ? std::min(ringNext_, arpFrame()) : ringNext_; }
  void dropHeld() {  // arpeggiator switched off
    nHeld_ = 0;
    arpOn_ = false;
  }
  // Seek: as reset(), but live notes still held keep feeding the arpeggiator,
  // which starts over at `clock`.
  void seek(int64_t clock);
  // A live note (tag without its echo bits) ended after `frames`: what is
  // scheduled of it gets that length. What sounds already is the caller's.
  void endLive(uint32_t note, int64_t frames);
  void dropLive();  // nothing of any live note is left in the stage
  // Tempo change: pending times/lengths after `clock` scaled by ratio.
  void rescale(int64_t clock, double ratio);
  int pending() const { return nRing_; }
  bool audiblePending() const;  // a scheduled event with a velocity that sounds

 private:
  struct Held {
    int64_t on = 0, off = 0;
    int pitch = 72;
    float vel = 1.f;
    int64_t songPos = 0;
    FxNote props;  // the input note (per-note properties for the arp notes)
  };
  void echo(const ChannelMisc& m, const FxNote& n, double stepFrames);
  void push(const FxNote& n);
  void runArp(const ChannelMisc& m, int64_t end, const StepClock& sc);
  int collect(int64_t end, FxNote* due);
  void findNext();
  int64_t arpFrame() const { return arpBase_ + static_cast<int64_t>(std::floor(arpRel_)); }
  void arpAt(int64_t frame) {
    arpBase_ = frame;
    arpRel_ = 0.0;
  }

  std::array<FxNote, kRing> ring_{};
  int nRing_ = 0;
  std::array<Held, kHeld> held_{};
  int nHeld_ = 0;
  bool arpOn_ = false;
  int64_t ringNext_ = kNever;  // earliest event in the ring
  int64_t arpBase_ = 0;        // the arp's first step; the next one is arpRel_ frames later
  double arpRel_ = 0.0;
  uint64_t arpCount_ = 0;
  uint64_t seed_ = 0;
  uint32_t seq_ = 0;
};

}  // namespace musian
