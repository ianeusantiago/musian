#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <vector>

#include "core/gain_ramp.h"
#include "core/spsc_queue.h"
#include "instruments/instrument.h"
#include "synth/envelope.h"
#include "synth/lfo.h"
#include "synth/oscillator.h"
#include "synth/svf.h"
#include "synth/synth_params.h"

namespace musian::synth {

// "Musian Synth": one per synth channel, created on the control thread with
// every voice and buffer preallocated. setParam()/flushParams()/param() are
// control-thread only; everything else runs on the audio thread and never
// allocates, locks or does I/O. Parameters cross over through a lock-free
// queue and are smoothed (10 ms) at control rate (every kTick frames).
class SynthEngine final : public Instrument {
 public:
  static constexpr int kPolyphony = 16;
  static constexpr int kSlots = kPolyphony * 2;  // stolen voices fade in spare slots
  static constexpr int kTick = 16;
  static constexpr int kMaxEvents = 128;
  static constexpr int kMaxBlock = 4096;
  static constexpr int kMaxHeld = 16;

  explicit SynthEngine(int sampleRate);
  int type() const override { return kSynth; }
  int paramCount() const override { return kParamCount; }

  // Control thread. false on a bad index or a value outside 0..1 (or NaN).
  bool setParam(int index, float value01) override;
  float param(int index) const override;
  void flushParams() override;  // retries values the queue had no room for

  // Audio thread. Starts a note `offset` frames into the next render();
  // lengthFrames >= 1 is the note-off time from its onset.
  // volMul scales the voice gain and panOff (-1..1) pans it (Misc tracking /
  // echo); the defaults change nothing.
  // `extra` (per-note properties, null = defaults): fine pitch (semitones),
  // amp release factor, cutoff / resonance offsets (-1..1 on the normalised
  // params), color group and porta (the voice starts at portaFrom semitones
  // and glides to its pitch over portaFrames, at control rate).
  using NoteExtra = Instrument::NoteExtra;
  void noteOn(int offset, int pitch, float velocity, int64_t lengthFrames, float volMul = 1.f, float panOff = 0.f,
              const NoteExtra* extra = nullptr) override;
  void noteOff(uint32_t tag) override;
  // Slide note: voices of `color` sounding (not releasing) at `offset` glide
  // linearly in semitones to `pitch` over `frames` (control rate). No voice starts.
  void slide(int offset, double pitch, int color, int64_t frames) override;
  // Glide time of porta notes (the synth's glide; 0 -> 50 ms).
  int portaFrames() const override;
  void releaseAll() override;  // every note into its release (transport stop)
  void releaseSounding();  // sounding notes into release; pending note-ons kept
  void resetVoices() override;
  // Export begin / end (sole renderer, no control thread writing): every
  // parameter settled at its last setParam() value, so an export does not
  // depend on what played before; then the live (automated) values return,
  // except where the knob moved meanwhile. Call resetVoices() after either.
  void beginExport() override;
  void endExport() override;  // hard stop: every voice/event cleared, as constructed (export)
  void fadeOutAll() override;  // 10 ms fade of every voice (channel removed)
  // Automation (audio thread): sets a parameter at once, no 10 ms smoothing
  // (a later setParam() wins until the next write); pitch offset in semitones.
  void automateParam(int index, float value01) override;
  void releaseAutomation() override {
    if (target_ == knob_) return;
    target_ = knob_;
    // Nothing sounds: the next note starts at the knobs.
    if (std::none_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; })) sm_ = target_;
  }
  void setPitchOffset(double semitones) override { pitchOffset_ = semitones; }
  // Adds n frames into busL/busR[insert] (clamped). Channel volume/pan use the
  // sampler's equal-power law; mute/solo (audible) ramp over 10 ms; a re-route
  // crossfades over 10 ms. framesPerBeat drives the tempo-synced LFO.
  // Returns true while some voice is sounding.
  bool render(float* const* busL, float* const* busR, int buses, int insert, float volume, float pan,
              bool audible, int n, double framesPerBeat);
  bool render(float* const* busL, float* const* busR, int buses, int n, const RenderContext& c) override {
    panLaw_ = c.panLaw;
    if (c.rampLeft <= 0) ramping_ = false;
    else if (c.rampLeft == c.rampTotal)
      ramping_ = std::any_of(voices_.begin(), voices_.end(), [](const Voice& v) { return v.on; });
    ramp_ = c;
    return render(busL, busR, buses, c.insert, c.volume, c.pan, c.audible, n, c.framesPerBeat);
  }
  // Tests: adds into L/R at unity gain, centred.
  void renderTo(float* L, float* R, int n, double framesPerBeat);
  bool rising() const override;       // some voice is in its envelope delay or attack
  int activeVoices() const;  // sounding and not stolen
  int fadingVoices() const;  // stolen, fading out

 private:
  struct ParamMsg {
    int index = 0;
    float value = 0;
  };
  struct Voice {
    bool on = false, stolen = false;
    int fade = 0;
    uint64_t age = 0;
    int64_t left = 0;     // frames to note-off (poly; 0 = none pending)
    int64_t elapsed = 0;  // frames since onset (LFO delay)
    float vel = 1.f;
    double cur = 60, target = 60, glideStep = 0;  // pitch in semitones
    OscState osc[3][2];
    uint32_t rng[2] = {0x9E3779B9u, 0x85EBCA6Bu};
    Envelope amp, filt;
    Svf svf[2];
    // Control-rate values.
    double dtL[3] = {}, dtR[3] = {};
    bool det[3] = {};
    float gl[3] = {}, gr[3] = {};
    float gain = 0.f, panL = 1.f, panR = 1.f;
    float volMul = 1.f, panOff = 0.f;
    float relMul = 1.f, cutOff = 0.f, resOff = 0.f;
    int color = 0;
    uint32_t tag = 0;  // live note (poly; mono keeps it in held_)
  };
  struct Event {
    int offset = 0, pitch = 60;
    float vel = 1.f;
    int64_t len = 1;
    float volMul = 1.f, panOff = 0.f;
    NoteExtra x;
    bool slide = false;
    double slidePitch = 60;
  };
  struct Held {
    double pitch = 60;
    float vel = 1.f;
    int64_t left = 0;
    uint32_t tag = 0;
  };

  void drainParams();
  void controlTick(double framesPerBeat);
  void voiceControl(Voice& v);
  void startNote(const Event& e);
  Voice& allocVoice();
  void initVoice(Voice& v, double pitch, float vel, int64_t len, double from = 0.0, int glideFrames = 0);
  void glideTo(Voice& v, double pitch);
  void applyExtra(Voice& v, const Event& e);
  void startSlide(const Event& e);
  void renderChunk(int n, double framesPerBeat);

  int sr_;
  int fadeFrames_;
  float smoothA_;
  // Control thread.
  std::array<float, kParamCount> ctl_{};
  std::array<bool, kParamCount> dirty_{};
  bool anyDirty_ = false;
  SpscQueue<ParamMsg, 1024> q_;
  // Audio thread.
  std::array<float, kParamCount> target_{}, sm_{};
  RenderContext ramp_;  // its ramp only
  bool ramping_ = false;
  std::array<float, kParamCount> knob_{};  // last value set by setParam (automation excluded)
  std::array<float, kParamCount> live_{}, liveKnob_{};  // while exporting_
  bool exporting_ = false;
  std::array<Voice, kSlots> voices_{};
  std::array<Event, kMaxEvents> events_{};
  int nEvents_ = 0;
  std::array<Held, kMaxHeld> held_{};
  int nHeld_ = 0;
  int monoVoice_ = -1;
  bool mono_ = false;
  uint64_t counter_ = 0;
  int tickPos_ = 0;
  Lfo lfo_;
  float lfoVal_ = 0.f;
  int panLaw_ = 0;
  double pitchOffset_ = 0.0;
  float mix_ = -1.f;
  int bus_ = -1, prevBus_ = 0, xfade_ = 0;
  std::vector<float> bufL_, bufR_;
};

}  // namespace musian::synth
