#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <vector>

#include "core/audio_buffer.h"

namespace musian {

namespace synth {
class SynthEngine;
}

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
};

// One channel-rack row: a decoded one-shot sample plus its mixer settings and
// step grid (always kMaxSteps long so length changes keep the steps).
struct Channel {
  static constexpr int kMaxSteps = 512;
  enum Kind { kSampler = 0, kSynth = 1 };
  int id = 0;
  int kind = kSampler;
  // Synth channels: the instrument, shared by every snapshot of the channel
  // (created/destroyed on the control thread, rendered on the audio thread).
  std::shared_ptr<synth::SynthEngine> synth;
  std::shared_ptr<const AudioBuffer> buffer;  // playable (maybe stretched)
  std::shared_ptr<const AudioBuffer> source;  // as decoded
  double originalBpm = 0;                     // 0 = unknown (never stretched)
  float volume = 0.78f;  // FL default, about -5.2 dB
  float pan = 0.0f;      // -1 (left) .. +1 (right)
  bool mute = false;
  bool solo = false;
  int insert = 0;  // mixer insert (0 = Master)
  std::vector<uint8_t> steps = std::vector<uint8_t>(kMaxSteps, 0);
  std::vector<Note> notes;  // piano roll (any order)
  SamplerParams sampler;
};

// One channel's data inside one pattern.
struct PatternChannel {
  int channel = 0;
  std::vector<uint8_t> steps = std::vector<uint8_t>(Channel::kMaxSteps, 0);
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
  void trigger(int channelId, int offset, double rate = 1.0, float gain = 1.f,
               int64_t lengthFrames = 0, const SamplerParams* params = nullptr);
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
  };
  void setMods(const ChannelMod* mods, int count) {
    mods_ = mods;
    nMods_ = mods ? count : 0;
  }
  void stopAll();
  void releaseAll();  // fade every voice out over 10 ms (transport stop)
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
    int cutAt = -1;       // frame of the next block where a cut/steal release starts
    bool fresh = false;   // triggered since the last render
    int cutBy = 0, cutGroup = 0;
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
  const ChannelMod* mods_ = nullptr;
  int nMods_ = 0;
};

}  // namespace musian
