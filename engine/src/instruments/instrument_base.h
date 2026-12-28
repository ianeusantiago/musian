#pragma once

#include <array>
#include <cstdint>
#include <span>
#include <vector>

#include "core/spsc_queue.h"
#include "instruments/instrument.h"

namespace musian {

// What the native instruments share: the lock-free parameter queue with 10 ms
// smoothing (every kTick frames), export save/restore, the events of a block
// fired at their exact frame, and the output stage (mute ramp, re-route
// crossfade, 10 ms fade of a removed channel). An instrument renders spans of
// at most kTick frames with constant parameters.
class InstrumentBase : public Instrument {
 public:
  static constexpr int kTick = 16;
  static constexpr int kMaxBlock = 4096;
  static constexpr int kMaxEvents = 512;

  int paramCount() const override { return static_cast<int>(ctl_.size()); }
  bool setParam(int index, float value01) override;
  float param(int index) const override;
  void flushParams() override;

  void noteOn(int offset, int pitch, float velocity, int64_t lengthFrames, float volMul, float panOff,
              const NoteExtra* extra) override;
  void noteOff(uint32_t tag) override;
  void slide(int offset, double pitch, int color, int64_t frames) override;
  void releaseAll() override;
  void resetVoices() override;
  void fadeOutAll() override;
  void automateParam(int index, float value01) override;
  void releaseAutomation() override;
  void setPitchOffset(double semitones) override { pitchOffset_ = semitones; }
  void beginExport() override;
  void endExport() override;
  bool rising() const override { return false; }
  bool render(float* const* busL, float* const* busR, int buses, int n, const RenderContext& ctx) override;

 protected:
  struct Event {
    int offset = 0;
    int pad = -1;  // >= 0: a pad preview (pitch unused)
    double pitch = 60;  // fine pitch included
    int key = 60;       // the note as played, 0..127
    float vel = 1.f;
    int64_t len = 1;
    float volMul = 1.f, panOff = 0.f;
    NoteExtra x;
    bool slide = false;
  };
  // A 10 ms crossfaded connection to one bus.
  struct Route {
    int bus = -1, prev = 0, xfade = 0;
    void to(int target, int fadeFrames) {
      if (bus < 0) {
        bus = target;
      } else if (target != bus) {
        prev = bus;
        bus = target;
        xfade = fadeFrames;
      }
    }
  };

  InstrumentBase(int sampleRate, std::span<const float> defaults);

  // Hooks (audio thread). beginBlock: ctx() is set, voices may be prepared.
  virtual void beginBlock() {}
  virtual void endBlock(int n) { (void)n; }
  virtual void startNote(const Event& e) = 0;
  virtual void startSlide(const Event& e) { (void)e; }
  virtual void endNote(uint32_t tag) { (void)tag; }  // noteOff() of a started note
  virtual void releaseVoices() = 0;
  virtual void clearVoices() = 0;
  virtual bool sounding() const = 0;
  // Adds frames [at, at + n) of the chunk into bufL_/bufR_ (n <= kTick).
  virtual void renderSpan(int at, int n) = 0;
  // Sends a finished chunk to the buses (default: bufL_/bufR_ to the channel's insert).
  virtual void finishChunk(int n);
  virtual void beginExportHook() {}

  void push(const Event& e);
  // Adds l/r[0, n) into the route's bus at chunk frame `at`, with the chunk's gain.
  void mix(Route& r, const float* l, const float* rr, int at, int n);
  // Equal-power pan as the sampler: k = volume x sqrt 2.
  static void panGains(double volume, double pan, float& l, float& r, int law = 0);

  float t(int i) const { return target_[static_cast<size_t>(i)]; }  // discrete values
  float s(int i) const { return sm_[static_cast<size_t>(i)]; }      // smoothed
  const RenderContext& ctx() const { return ctx_; }
  double pitchOffset() const { return pitchOffset_; }
  int buses() const { return buses_; }
  int tickPos() const { return tickPos_; }
  int blockFrame() const { return done_ + pos_; }  // of the span, in the render() call
  bool exporting() const { return exporting_; }

  const int sr_;
  const int fadeFrames_;  // 10 ms
  std::vector<float> bufL_, bufR_;
  Route out_;  // to the channel's insert

 private:
  struct ParamMsg {
    int index = 0;
    float value = 0.f;
  };
  void drainParams();
  void smoothTick();
  void renderChunk(int n);
  int rampSpan(int at);  // sets the volume and pan of a span; its longest length, 0 = any

  float smoothA_;
  // Control thread.
  std::vector<float> ctl_;
  std::vector<uint8_t> dirty_;
  bool anyDirty_ = false;
  SpscQueue<ParamMsg, 1024> q_;
  // Audio thread.
  std::vector<float> target_, sm_, knob_;  // knob_: last setParam value (automation excluded)
  std::vector<float> live_, liveKnob_;     // while exporting_
  bool exporting_ = false, smoothing_ = false;
  std::vector<Event> events_;  // sorted by offset, same offset in arrival order
  int nEvents_ = 0;
  RenderContext ctx_;
  float volume_ = 1.f, pan_ = 0.f;  // of the channel; ctx_ has those of the span
  bool ramping_ = false;
  double pitchOffset_ = 0.0;
  int tickPos_ = 0;
  float mix_ = -1.f;
  int dying_ = -1;  // frames left of the removal fade, -1 none
  std::vector<float> gain_;
  float* const* busL_ = nullptr;
  float* const* busR_ = nullptr;
  int buses_ = 1, done_ = 0, pos_ = 0;
};

}  // namespace musian
