#pragma once

#include <cstdint>
#include <memory>

namespace musian {

struct InsParams;

// A generator channel's sound source (everything but the sampler and layers).
// Created on the control thread with every voice and buffer preallocated.
// setParam() / param() / flushParams() are control-thread only; everything
// else runs on the audio thread and never allocates, locks or does I/O.
// Parameters are normalised 0..1. The engine makes one virtual call per
// stretch between two notes (render) or event, never per sample.
class Instrument {
 public:
  // Stable ids (musian_add_instrument_channel); never renumbered.
  enum Type : int { kNone = 0, kSynth = 1, kKick = 2, kTriOsc = 3, kDrumPads = 4 };

  virtual ~Instrument() = default;
  virtual int type() const = 0;

  // Control thread. setParam: false on a bad index or a value outside 0..1 (or NaN).
  virtual int paramCount() const = 0;
  virtual bool setParam(int index, float value01) = 0;
  virtual float param(int index) const = 0;
  virtual void flushParams() = 0;  // retries values the queue had no room for

  // Per-note properties: fine pitch (semitones), envelope release factor,
  // Mod X / Mod Y offsets (synth: cutoff / resonance), color group and porta
  // (starts at portaFrom semitones, glides over portaFrames). `velocity` is the
  // note's own velocity, before the Misc tracking.
  struct NoteExtra {
    double fine = 0.0;
    float releaseMul = 1.f, cutoffOff = 0.f, resOff = 0.f;
    int color = 0;
    bool porta = false;
    double portaFrom = 0.0;
    int portaFrames = 0;
    float velocity = 1.f;
    uint32_t tag = 0;  // live note (core/live_notes.h): ended by noteOff(tag); 0 = none
  };
  // Starts a note `offset` frames into the next render(); lengthFrames >= 1 is
  // the note-off time from its onset. volMul scales the voice gain, panOff
  // (-1..1) pans it. extra null = defaults.
  virtual void noteOn(int offset, int pitch, float velocity, int64_t lengthFrames, float volMul, float panOff,
                      const NoteExtra* extra) = 0;
  // Ends the note started with this tag at the next rendered frame, as if its
  // length ran out there. One-shots ring on.
  virtual void noteOff(uint32_t tag) = 0;
  // Voices of `color` sounding at `offset` glide to `pitch` over `frames`.
  virtual void slide(int offset, double pitch, int color, int64_t frames) = 0;
  // Preview of one pad, whatever its note (Drum Pads; others ignore it).
  virtual void padOn(int pad, float velocity) {
    (void)pad;
    (void)velocity;
  }
  // Glide time of porta notes; 0 = the channel's slide time (50 ms when unset).
  virtual int portaFrames() const { return 0; }
  virtual void releaseAll() = 0;   // transport stop
  virtual void resetVoices() = 0;  // hard stop: every voice/event cleared, as constructed
  virtual void fadeOutAll() = 0;   // 10 ms fade of everything (channel removed)
  // Automation: sets a parameter at once (a later setParam() wins until the
  // next write); pitch offset of the whole instrument in semitones.
  virtual void automateParam(int index, float value01) = 0;
  // Automated parameters go back to their last setParam() value, smoothed.
  virtual void releaseAutomation() = 0;
  virtual void setPitchOffset(double semitones) = 0;
  // Export (sole renderer): every parameter settled at its last setParam()
  // value, then the live (automated) values return, except where the knob
  // moved meanwhile. Call resetVoices() after either.
  virtual void beginExport() = 0;
  virtual void endExport() = 0;
  // Nearly silent now, but something is still to come (export tail).
  virtual bool rising() const = 0;
  // Its output reaches an insert with audible[i] set (insert = the channel's).
  virtual bool reaches(const bool* audible, int inserts, int insert) const {
    return insert >= 0 && insert < inserts && audible[insert];
  }

  // The channel's state for one block.
  struct RenderContext {
    int insert = 0;
    float volume = 1.f, pan = 0.f;  // pan -1..1, levels and automation applied
    bool audible = true;            // mute / solo
    double framesPerBeat = 0.0;
    bool playing = false;            // the transport runs (global LFOs advance)
    const InsParams* ins = nullptr;  // INS tab (null = defaults)
    float modX = -1.f, modY = -1.f;  // >= 0: automation in place of the INS Mod X / Mod Y
    float levelModX = 0.f, levelModY = 0.f;  // Misc level offsets
    int panLaw = 0;                          // PanLaw of `pan` and of note pans
    // What sounded when the ramp began fades from this volume and pan to those
    // above, in what is left of rampTotal frames.
    int rampLeft = 0, rampTotal = 1;
    float rampVolume = 1.f, rampPan = 0.f;
  };
  // Adds n frames into busL/busR[insert] (clamped). Mute/solo ramp and
  // re-routes crossfade over 10 ms. True while something is sounding.
  virtual bool render(float* const* busL, float* const* busR, int buses, int n, const RenderContext& ctx) = 0;
};

// Null for an unknown type. Control thread.
std::shared_ptr<Instrument> createInstrument(int type, int sampleRate);
int instrumentParamCount(int type);                  // -1 unknown type
float instrumentParamDefault(int type, int param);   // NaN unknown type / param

}  // namespace musian
