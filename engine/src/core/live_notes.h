#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <memory>

#include "core/note_fx.h"
#include "core/sampler.h"
#include "core/spsc_queue.h"

namespace musian {

// One message on its way to the audio thread.
struct LiveEvent {
  enum Kind : uint8_t {
    kMidi,   // status, d1, d2 of a device; notes go to the target channel
    kOn,     // the app: channel, pitch, vel
    kOff,    // the app: channel, pitch
    kPanic,  // every live note of every source ends
    kGone    // the source closed or lost messages: its notes, pedal and wheel reset
  };
  Kind kind = kMidi;
  uint8_t status = 0, d1 = 0, d2 = 0;
  int handle = 0;  // device, 0 = the app
  int channel = 0, pitch = 0;
  float vel = 0.f;
  int64_t timeNs = 0;  // steady clock when it happened
};

// An event as the app reads it (MusianMidiEvent in musian_engine.h).
struct LiveStamp {
  enum Type : int { kNoteOn = 1, kNoteOff, kController, kPitchBend, kPressure, kLost, kTransport };
  enum State : int { kStopped = 0, kPlaying = 1, kLeadIn = 2 };
  int64_t frame = 0;
  double tick = 0.0;
  int64_t clock = 0;
  int type = 0, device = 0, midiChannel = 0, data = 0;
  float value = 0.f;
  int channel = 0, state = 0, pass = 0, pattern = 0;
  bool forced = false;
  int note = 0;
};

// Where the song was at each recent frame of the live clock: what an event is
// stamped from. Audio thread.
class SongTrace {
 public:
  struct Piece {
    int64_t clock = 0, length = 0;
    int64_t frame = 0;     // song (or pattern) frame at `clock`
    double tick = 0.0;     // the same in ticks
    double fpb = 1.0;      // frames per quarter there
    bool mapped = false;   // ticks come from the tempo map
    int state = LiveStamp::kStopped, pattern = 0;
    int pass = 0;          // set by add()
  };
  struct Place {
    int64_t frame = 0;
    double tick = 0.0;
    bool mapped = false;  // tick still to be read from the map
    int state = 0, pass = 0, pattern = 0;
  };
  // The newest piece goes on with p: extended, nothing to add.
  bool extend(const Piece& p);
  // true: a new stretch begins (another state or pattern, or the playhead jumped).
  bool add(Piece& p);
  Place at(int64_t clock) const;

 private:
  bool goesOn(const Piece& p) const;
  static constexpr int kPieces = 512;
  const Piece& piece(int back) const {  // 0 = the newest
    return pieces_[static_cast<size_t>((next_ - 1 - back + kPieces) % kPieces)];
  }
  std::array<Piece, kPieces> pieces_{};
  int next_ = 0, count_ = 0, pass_ = 0;
};

// Notes played now: on with no known length, off, pedal, wheel. Who owns what:
// - Producers only push: each source has its own SPSC queue. Slot 0 is the
//   app's (control thread); slots 1.. are a device's (its MIDI thread, or the
//   control thread once the source is closed). They hold no note state.
// - The audio thread owns every held note, from the note-on it applies to the
//   note-off it sends to the generators. Nothing else can end or keep one.
// - A full queue drops the message and counts it. If that message could have
//   ended something, the source is marked and all it holds is released.
// Every note-off reaches exactly the voices of its note through the note's
// tag, whatever happened to the layer, the target or the settings meanwhile.
class LiveNotes {
 public:
  static constexpr int kSlots = 9;  // the app and up to 8 devices
  static constexpr int kHeld = 256;
  static constexpr int64_t kNever = NoteFx::kNever;

  // What the engine does for it (audio thread).
  class Host {
   public:
    virtual ~Host() = default;
    virtual bool liveChannel(int channel) const = 0;  // exists
    // Starts the note on every channel it reaches; addRoute() for each.
    virtual void liveStart(int channel, int pitch, float velocity, uint32_t tag) = 0;
    virtual void liveStop(int channel, uint32_t tag) = 0;
    // The note is `frames` long: scheduled parts of it (NoteFx) take that length.
    virtual void liveNoteEnded(int channel, uint32_t note, int64_t frames) = 0;
    virtual void liveSilence() = 0;  // nothing scheduled of live notes is left
    virtual double liveTick(int64_t frame) const = 0;  // through the tempo map
    virtual double liveFpb(int64_t frame) const = 0;
  };

  explicit LiveNotes(int sampleRate) : sampleRate_(sampleRate), pending_(std::make_unique<Pending[]>(kPending)) {}

  // Producers. false: dropped (counted).
  bool send(int slot, const LiveEvent& e);
  // Control thread.
  void configure(int slot, int curve, float bendSemis);  // curve 0 soft, 1 linear, 2 hard
  void setTarget(int channel) { target_.store(channel, std::memory_order_release); }
  void setLatency(int frames) { latency_.store(frames, std::memory_order_release); }
  int latency() const { return latencyNow_; }  // audio thread: of the output that renders now, 0 = none
  void requestDiscard() { discard_.store(true, std::memory_order_release); }  // what waits is stale
  int64_t dropped() const { return dropped_.load(std::memory_order_acquire); }
  bool poll(LiveStamp& out) { return out_.pop(out); }

  // Renderer. A device callback of n frames begins at nowNs: events keep their
  // distance to each other (they sound one buffer later) and are stamped with
  // the position heard as they were played. Not timed (offline): they happen
  // at the next frame rendered.
  void beginCallback(int n, int64_t nowNs);
  void beginUntimed();
  void take(Host& h);   // queues -> pending. Before the snapshots are adopted: they then hold every channel meant
  void sweep(Host& h);  // notes of removed channels end
  bool startsBefore(int64_t clock) const;  // a note-on waits that is due before it
  // The next frame (of clock()) where something changes what sounds. What
  // changes nothing (controllers) is stamped on the way.
  int64_t nextDue(Host& h);
  void run(int64_t clock, Host& h);  // everything due up to `clock`
  void advance(int n);               // block done
  int64_t clock() const { return clock_; }
  // A piece of the song rendered from clock() on. marks: a new stretch is told to the app.
  void trace(SongTrace::Piece p, bool marks, Host& h);
  // Called from liveStart(). Its voices end `shift` + k x echo steps after the
  // key. false: no room, the note must not start there.
  bool addRoute(int channel, uint32_t tag, double stepFrames = 0.0, float shift = 0.f, float echoTime = 0.f,
                int echoes = 0);
  void dropAll(Host& h);     // transport stop: every note ends now
  void discardAll(Host& h);  // export: also everything that waits, pedals and wheels
  void discardInput();       // while exporting
  const Sampler::Bend* bends() const { return bends_.data(); }
  int bendCount() const { return nBends_; }
  double bendSemis(int channel) const;
  int heldForTest() const { return nHeld_; }

 private:
  static constexpr int kPending = 2048, kRoutes = 1024, kOffs = 1024, kWheels = 64;
  struct Slot {
    SpscQueue<LiveEvent, 1024> q;
    std::atomic<bool> lost{false};
    std::atomic<int> curve{1};
    std::atomic<float> bendRange{2.f};
    // Audio thread.
    int64_t lastAt = 0, lastClock = 0;
    uint16_t pedal = 0;  // bit per MIDI channel
    float wheel = 0.f;   // semitones
  };
  struct Pending {
    LiveEvent e;
    int slot = 0, target = 0;
    int64_t at = 0;     // sounds
    int64_t clock = 0;  // was played
  };
  struct Held {
    int slot = 0, handle = 0, midiChannel = 0, pitch = 0, channel = 0;
    uint32_t note = 0;
    int64_t at = 0;
    bool keyUp = false;  // kept by the pedal
  };
  struct Route {
    uint32_t note = 0;
    int channel = 0, echoes = 0;
    double stepFrames = 0.0;
    float shift = 0.f, echoTime = 0.f;
  };
  struct Off {
    int64_t at = 0;
    int channel = 0;
    uint32_t tag = 0;
  };
  struct Wheel {
    int slot = 0, channel = 0;
    float semis = 0.f;
  };

  static bool ends(const LiveEvent& e);     // losing it could leave something on
  static bool audible(const LiveEvent& e);  // changes what sounds
  bool queue(int slot, const LiveEvent& e, int64_t at, int64_t clock);
  void apply(const Pending& p, Host& h);
  void midi(const Pending& p, Host& h);
  void noteOn(const Pending& p, int midiChannel, int pitch, float vel, int channel, Host& h);
  void noteOff(const Pending& p, int midiChannel, int pitch, int channel, Host& h);
  int find(int slot, int midiChannel, int pitch, int channel) const;
  // Held note i ends at now_. hard: its echoes too, at once.
  void end(int i, int64_t clock, bool forced, bool hard, Host& h);
  void endSlot(int slot, int midiChannel, bool pedalOnly, int64_t clock, bool forced, Host& h);  // -1 = any channel
  void resetSlot(int slot, int64_t clock, Host& h);
  void setWheel(int slot, float semis);
  void bendChannel(int slot, int channel);
  void sumWheels();
  void emit(LiveStamp s, int64_t clock, Host& h);
  void push(const LiveStamp& s);
  // When what is rendered now was played: events sound one buffer later.
  int64_t playedNow() const { return timed_ ? std::max<int64_t>(0, clock_ - buffer_) : clock_; }

  const int sampleRate_;
  std::array<Slot, kSlots> slots_;
  std::atomic<int> target_{0}, latency_{0};
  std::atomic<bool> discard_{false};
  std::atomic<int64_t> dropped_{0};
  SpscQueue<LiveStamp, 4096> out_;
  // Audio thread.
  bool outLost_ = false;
  int64_t lastStamp_ = 0;
  int64_t clock_ = 0;  // frames rendered, exports excluded; never restarts
  int64_t now_ = 0;    // frame being applied
  bool timed_ = false, anchored_ = false;
  double anchor_ = 0.0;  // seconds: steady clock minus clock_
  int64_t blockEnd_ = 0;
  int buffer_ = 0, latencyNow_ = 0;
  std::unique_ptr<Pending[]> pending_;  // [head_, tail_), in time order
  int head_ = 0, tail_ = 0;
  std::array<Held, kHeld> held_{};
  int nHeld_ = 0;
  uint32_t lastNote_ = 0;
  std::array<Route, kRoutes> routes_{};
  int nRoutes_ = 0;
  std::array<Off, kOffs> offs_{};
  int nOffs_ = 0;
  std::array<Wheel, kWheels> wheels_{};
  int nWheels_ = 0;
  std::array<Sampler::Bend, kWheels> bends_{};
  std::array<double, kWheels> bendSemis_{};
  int nBends_ = 0;
  SongTrace trace_;
};

}  // namespace musian
