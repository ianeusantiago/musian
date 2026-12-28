#pragma once

#include <array>
#include <cmath>
#include <cstdint>
#include <memory>
#include <vector>

#include "core/audio_buffer.h"
#include "core/ins_mod.h"
#include "core/load_meter.h"
#include "core/note_fx.h"

namespace musian {

class Instrument;

// Piano-roll note. Ticks at PPQ 96 (1 step = 24 ticks); pitch MIDI 0..127,
// kRootPitch plays the sample unpitched.
struct Note {
  static constexpr int kPpq = 96;
  static constexpr int kRootPitch = 72;  // C5 in FL naming
  int32_t start = 0;   // >= 0
  int32_t length = 24; // >= 1
  uint8_t pitch = kRootPitch;
  float velocity = 0.78f;  // 0..1, linear gain
  bool muted = false;
  // Per-note properties (FL Piano Roll, plan 20). Defaults change nothing.
  static constexpr int kColors = 16;
  float pan = 0.f;        // -1..1, added to the channel pan (clamped)
  float release = 0.5f;   // 0..1: volume-envelope release x 4^(2 release - 1) (0.5 = x1)
  float modX = 0.f;       // -1..1, added to Mod X (synth: filter cutoff)
  float modY = 0.f;       // -1..1, added to Mod Y (synth: resonance)
  float finePitch = 0.f;  // -1..1 = -100..+100 cents
  bool slide = false;     // glides the sounding voices of its color group, starts none
  bool porta = false;     // starts at the previous note's pitch and glides to its own
  uint8_t color = 0;      // 0..15 group (slides/porta act inside one group)
  // Release property -> envelope release time factor (0.25..4, 0.5 -> exactly 1).
  static float releaseMul(float r) { return r == 0.5f ? 1.f : std::exp2((r - 0.5f) * 4.f); }
};

// Per-step properties (FL Graph Editor, plan 21). Defaults = the plain step.
struct StepProps {
  static constexpr int kMaxRep = 8;
  static constexpr float kDefaultVelocity = 0.78f;
  uint8_t pitch = Note::kRootPitch;
  uint8_t rep = 0;          // 0/1 one hit; N: N evenly spaced hits inside the step
  float velocity = kDefaultVelocity;
  float release = 0.5f, finePitch = 0.f, modX = 0.f, modY = 0.f, pan = 0.f;
  float shift = 0.f;        // 0..1 step, onset delay after swing
  bool isDefault() const {
    return pitch == Note::kRootPitch && rep <= 1 && velocity == kDefaultVelocity && release == 0.5f &&
           finePitch == 0.f && modX == 0.f && modY == 0.f && pan == 0.f && shift == 0.f;
  }
};

// Sampler channel settings (FL Channel settings, Sample/Keyboard/Misc). The
// defaults reproduce the plain one-shot player bit for bit. Positions are
// fractions of the playable buffer (= source positions when stretched).
struct SamplerParams {
  static constexpr int kCount = 16;  // param ids, see musian_engine.h
  float startOffset = 0.f;           // 0..1
  bool loopOn = false;               // loops [loopStart, loopEnd) while held
  float loopStart = 0.f, loopEnd = 1.f;
  bool pingPong = false;
  int declick = 1;  // 0 none, 1 out only, 2 transient, 3 generic, 4 smooth, 5 crossfade
  bool reverse = false;
  int rootNote = Note::kRootPitch;   // MIDI note that plays unpitched
  float fineCents = 0.f;             // -100..100
  float pitchCents = 0.f;            // -200..200 (PITCH knob; automation kind 2)
  int maxVoices = 0;                 // 0 = unlimited (global cap), 1..32
  bool mono = false, porta = false;
  float slideMs = 0.f;               // 0..2000
  int cutGroup = 0, cutBy = 0;       // 0 = none, 1..32
  InsParams ins;
};

// One channel-rack row: a decoded one-shot sample plus its mixer settings and
// step grid (always kMaxSteps long so length changes keep the steps).
struct Channel {
  static constexpr int kMaxSteps = 512;
  enum Kind { kSampler = 0, kSynth = 1, kLayer = 2, kInstrument = 3 };
  int id = 0;
  int kind = kSampler;
  // kSynth / kInstrument: the generator, shared by every snapshot of the channel
  // (created/destroyed on the control thread, rendered on the audio thread).
  std::shared_ptr<Instrument> instrument;
  std::shared_ptr<const AudioBuffer> buffer;  // playable (maybe stretched)
  std::shared_ptr<const AudioBuffer> source;  // as decoded
  double originalBpm = 0;                     // 0 = unknown (never stretched)
  float volume = 0.78f;  // FL default, about -5.2 dB
  float pan = 0.0f;      // -1 (left) .. +1 (right)
  bool mute = false;
  bool solo = false;
  // Published snapshots only: solo, or a child of a soloed (unmuted) layer.
  bool soloEff = false;
  int insert = 0;  // mixer insert (0 = Master)
  std::vector<uint8_t> steps = std::vector<uint8_t>(kMaxSteps, 0);
  std::vector<StepProps> stepProps;  // empty = all defaults, else kMaxSteps
  std::vector<int> layerChildren;    // kLayer: channels it triggers (acyclic)
  std::vector<Note> notes;  // piano roll (any order)
  SamplerParams sampler;
  ChannelMisc misc;  // both kinds (synth channels: no Mod X / Mod Y)
};

// One channel's data inside one pattern.
struct PatternChannel {
  int channel = 0;
  std::vector<uint8_t> steps = std::vector<uint8_t>(Channel::kMaxSteps, 0);
  std::vector<StepProps> stepProps;  // empty = all defaults, else kMaxSteps
  std::vector<Note> notes;
};

// A pattern: its own length and per-channel steps/notes (channels are global).
struct Pattern {
  static constexpr int kDefaultId = 1;  // "Pattern 1", exists from the start
  static constexpr int kMax = 999;
  int id = kDefaultId;
  int length = 16;  // steps
  std::vector<PatternChannel> channels;
};

// Immutable once published; swapped atomically by the owner (like TimelineSnapshot).
// Patterns are shared immutable objects (structural sharing): an edit clones
// only the edited pattern, so publishing copies pointers, not pattern data.
// The engine plays steps/notes from `patterns` (current = PAT mode);
// channels[].steps/notes and `length` are only used by direct sequencer callers.
// Snapshots (and so the last pattern references) are destroyed on the control
// thread; the audio thread reads patterns through raw pointers only.
struct PatternSnapshot {
  std::vector<Channel> channels;
  int length = 16;     // steps (1/16 notes)
  float swing = 0.0f;  // 0..1
  std::vector<std::shared_ptr<const Pattern>> patterns;
  int current = Pattern::kDefaultId;
  // Real-time safe lookup (no refcount traffic).
  const Pattern* find(int id) const {
    for (const auto& p : patterns)
      if (p->id == id) return p.get();
    return nullptr;
  }
};

// Polyphonic one-shot sample player. All voices are preallocated; trigger()
// and render() are real-time safe (no allocation, locks or I/O).
class Sampler {
 public:
  static constexpr int kMaxVoices = 32;

  explicit Sampler(int sampleRate);
  // Starts channelId's sample `offset` frames into the next render() block.
  // With kMaxVoices sounding, the oldest is stolen and faded out over 10 ms.
  // `rate` resamples (linear interpolation; 2 = octave up) the channel's
  // playable (stretched) buffer; `gain` scales the voice; with lengthFrames > 0
  // the voice is released (10 ms fade) that many frames after its onset.
  // `params` (null = defaults) apply the channel settings: start offset,
  // reverse, declick ramps, per-channel voice cap / mono (the oldest voice of
  // the channel releases over 10 ms at `offset`), cut groups (voices of every
  // channel whose cutBy equals params->cutGroup release over 10 ms at
  // `offset`, sample-accurate even when the cutting trigger arrives first)
  // and porta (the new voice glides from the channel's latest voice's rate
  // over slideMs). Loop points and pitchCents are read live from the snapshot.
  // panOff / modXOff / modYOff (NoteFx echo, tracking) are added to the
  // channel's pan and INS Mod X / Mod Y base for this voice only.
  // `extra` (per-note properties, null = defaults): color group, INS volume
  // release factor and per-note porta (replaces the channel porta: the voice
  // starts at portaRatio x its rate and glides to it over portaFrames,
  // exponentially in rate = linearly in semitones).
  struct NoteExtra {
    int color = 0;
    float releaseMul = 1.f;
    bool porta = false;
    double portaRatio = 1.0;
    int portaFrames = 0;
    uint32_t tag = 0;  // live note: ended by noteOff(tag); 0 = none
  };
  void trigger(int channelId, int offset, double rate = 1.0, float gain = 1.f,
               int64_t lengthFrames = 0, const SamplerParams* params = nullptr, float panOff = 0.f,
               float modXOff = 0.f, float modYOff = 0.f, const NoteExtra* extra = nullptr);
  // Ends channelId's note started with this tag at the next rendered frame, as
  // if its length ran out there.
  void noteOff(int channelId, uint32_t tag);
  // Slide note: every voice of channelId in `color` sounding (not releasing)
  // at `offset` of the next render() glides from its current rate to `rate`
  // linearly in semitones over `frames`, then stays there. Starts no voice.
  // Up to kMaxSlides per block (more are dropped).
  static constexpr int kMaxSlides = 64;
  void slide(int channelId, int color, int offset, double rate, int64_t frames);
  // Adds all voices into outL/outR for n frames. Buffers are only read through
  // `snap` or `prev`. A voice whose channel left `snap` but is still in `prev`
  // (the snapshot just replaced) fades out over 10 ms from prev's buffer; one
  // in neither stops at once. Mute/solo ramp over 10 ms. When a channel's
  // buffer was swapped (stretch), the play position is rescaled to the new
  // length. Returns true while some voice still needs `prev` (keep it alive).
  bool render(const PatternSnapshot& snap, float* outL, float* outR, int n,
              const PatternSnapshot* prev = nullptr);
  // Same, but each voice adds into busL/busR[channel.insert] (clamped to
  // 0..buses-1). A voice whose channel was re-routed crossfades from the old
  // bus to the new one over 10 ms (gains sum to 1, never both at full).
  bool render(const PatternSnapshot& snap, float* const* busL, float* const* busR, int buses,
              int n, const PatternSnapshot* prev = nullptr);
  // Audio thread: per-channel volume/pan/rate overrides (automation) used by
  // the following render() calls; the array must outlive them. count 0 clears.
  struct ChannelMod {
    int channel = 0;
    float volume = 0.f, pan = 0.f;
    double rate = 1.0;  // multiplies each voice's rate (replaces pitchCents)
    float modX = -1.f, modY = -1.f;  // >= 0: replaces the INS Mod X / Mod Y base
    bool hasLevels = false;  // true: these replace the channel's Misc levels
    float levelPan = 0.f, levelVol = 1.f, levelModX = 0.f, levelModY = 0.f;
  };
  void setMods(const ChannelMod* mods, int count) {
    mods_ = mods;
    nMods_ = mods ? count : 0;
  }
  // Audio thread: voices of `channel` that sounded when the ramp began fade
  // from this volume and pan (levels applied) to the channel's in what is left
  // of `total` frames. As setMods(); the engine counts `left` down.
  struct Ramp {
    int channel = 0, left = 0, total = 1;
    float volume = 0.f, pan = 0.f;
  };
  void setRamps(const Ramp* ramps, int count) {
    ramps_ = ramps;
    nRamps_ = ramps ? count : 0;
  }
  // Audio thread: tempo (tempo-synced INS times) and whether the transport
  // runs (global LFO phases advance only then), for the following renders.
  void setPanLaw(int law) { panLaw_ = law; }  // PanLaw
  void setClock(double framesPerBeat, bool playing) {
    framesPerBeat_ = framesPerBeat;
    playing_ = playing;
  }
  void setLoadMeter(LoadMeter* m) { load_ = m; }  // cost per channel (before the first render)
  // Audio thread: channels bent by a live pitch wheel (rate factors), as setMods().
  struct Bend {
    int channel = 0;
    double rate = 1.0;
  };
  void setBends(const Bend* bends, int count) {
    bends_ = bends;
    nBends_ = bends ? count : 0;
  }
  void stopAll();  // hard stop; global LFOs restart too (as in a new sampler)
  void releaseAll();  // fade every voice out over 10 ms (transport stop)
  bool playing(int channel) const;  // some voice of the channel still runs
  int activeVoices() const;     // sounding, not releasing
  int releasingVoices() const;  // fading out after being stolen

 private:
  struct Voice {
    bool on = false;
    bool releasing = false;
    int channelId = 0;
    double pos = 0;    // next sample frame (fractional when pitched)
    double rate = 1.0;
    float gain = 1.f;
    int64_t noteLeft = 0;  // frames until note-off (0 = one-shot)
    int delay = 0;     // frames to wait inside the next block
    int fadeLeft = 0;  // releasing: frames until silent
    uint64_t age = 0;  // trigger order (smaller = older)
    float mix = -1.f;  // mute/solo ramp gain 0..1 (<0: not rendered yet)
    const AudioBuffer* buf = nullptr;  // identity only, never dereferenced
    int64_t bufFrames = 0;
    int bus = -1;     // target bus (<0: not rendered yet)
    int prevBus = 0;  // fading out of this bus while xfade > 0
    int xfade = 0;
    // Channel settings (fixed at trigger).
    float startFrac = 0.f;
    bool placed = false;  // start position resolved (needs the buffer length)
    bool reverse = false;
    int dir = 1;          // read direction (ping-pong flips it)
    bool held = false;    // note still held: the loop may run
    bool inLoop = false;  // entered [loopStart, loopEnd)
    int attackLeft = 0, attackTotal = 0;  // declick in
    int outFrames = 0;    // declick out at note-off (0 = stop at once)
    int fadeTotal = 0;    // length of the running release
    double glide = 1.0, glideMul = 1.0;   // porta: rate factor -> 1
    int glideLeft = 0;
    double bend = 1.0, bendMul = 1.0, bendEnd = 1.0;  // slide: rate factor 1 -> bendEnd / rate
    int64_t bendLeft = 0;
    int color = 0;
    uint32_t tag = 0;  // live note
    float relMul = 1.f;
    int cutAt = -1;       // frame of the next block where a cut/steal release starts
    bool fresh = false;   // triggered since the last render
    int cutBy = 0, cutGroup = 0;
    float panOff = 0.f, modXOff = 0.f, modYOff = 0.f;
    // INS modulation (per voice, retriggered at every note-on).
    InsVoice ins;
    int64_t played = 0;     // frames output since the onset
  };
  void release(Voice& v, int frames) {
    v.releasing = true;
    v.fadeLeft = v.fadeTotal = frames;
  }
  // Starts v's 10 ms release at `offset` of the next block (earliest wins).
  static void cutAtFrame(Voice& v, int offset) {
    if (v.cutAt < 0 || offset < v.cutAt) v.cutAt = offset;
  }
  // Stolen voices need a slot while they fade, hence twice the cap.
  std::array<Voice, kMaxVoices * 2> voices_{};
  int sampleRate_;
  int fadeFrames_;
  uint64_t counter_ = 0;
  int panLaw_ = 0;
  double framesPerBeat_ = 0.0;
  bool playing_ = false;
  // Global LFO phases, one set per channel (free-running while playing).
  struct ChanPhase {
    int channel = 0;
    std::array<double, InsParams::kTargets> phase{};
  };
  static constexpr int kMaxPhaseChannels = 256;
  std::array<ChanPhase, kMaxPhaseChannels> phases_{};
  int nPhases_ = 0;
  ChanPhase* chanPhase(int channel, bool create);
  const ChannelMod* mods_ = nullptr;
  int nMods_ = 0;
  const Ramp* ramps_ = nullptr;
  int nRamps_ = 0;
  const Bend* bends_ = nullptr;
  int nBends_ = 0;
  struct Slide {
    int channel = 0, color = 0, at = 0;
    double rate = 1.0;
    int64_t frames = 1;
  };
  std::array<Slide, kMaxSlides> slides_{};  // pending for the next render(), sorted by `at`
  int nSlides_ = 0;
  LoadMeter* load_ = nullptr;
};

}  // namespace musian
