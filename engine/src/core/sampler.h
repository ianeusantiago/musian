#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <vector>

#include "core/audio_buffer.h"

namespace musian {

// One channel-rack row: a decoded one-shot sample plus its mixer settings and
// step grid (always kMaxSteps long so length changes keep the steps).
struct Channel {
  static constexpr int kMaxSteps = 512;
  int id = 0;
  std::shared_ptr<const AudioBuffer> buffer;  // playable (maybe stretched)
  std::shared_ptr<const AudioBuffer> source;  // as decoded
  double originalBpm = 0;                     // 0 = unknown (never stretched)
  float volume = 0.78f;  // FL default, about -5.2 dB
  float pan = 0.0f;      // -1 (left) .. +1 (right)
  bool mute = false;
  bool solo = false;
  std::vector<uint8_t> steps = std::vector<uint8_t>(kMaxSteps, 0);
};

// Immutable once published; swapped atomically by the owner (like TimelineSnapshot).
struct PatternSnapshot {
  std::vector<Channel> channels;
  int length = 16;     // steps (1/16 notes)
  float swing = 0.0f;  // 0..1
};

// Polyphonic one-shot sample player. All voices are preallocated; trigger()
// and render() are real-time safe (no allocation, locks or I/O).
class Sampler {
 public:
  static constexpr int kMaxVoices = 32;

  explicit Sampler(int sampleRate);
  // Starts channelId's sample `offset` frames into the next render() block.
  // With kMaxVoices sounding, the oldest is stolen and faded out over 10 ms.
  void trigger(int channelId, int offset);
  // Adds all voices into outL/outR for n frames. Buffers are only read through
  // `snap` or `prev`. A voice whose channel left `snap` but is still in `prev`
  // (the snapshot just replaced) fades out over 10 ms from prev's buffer; one
  // in neither stops at once. Mute/solo ramp over 10 ms. When a channel's
  // buffer was swapped (stretch), the play position is rescaled to the new
  // length. Returns true while some voice still needs `prev` (keep it alive).
  bool render(const PatternSnapshot& snap, float* outL, float* outR, int n,
              const PatternSnapshot* prev = nullptr);
  void stopAll();
  void releaseAll();  // fade every voice out over 10 ms (transport stop)
  int activeVoices() const;     // sounding, not releasing
  int releasingVoices() const;  // fading out after being stolen

 private:
  struct Voice {
    bool on = false;
    bool releasing = false;
    int channelId = 0;
    int64_t pos = 0;   // next sample frame
    int delay = 0;     // frames to wait inside the next block
    int fadeLeft = 0;  // releasing: frames until silent
    uint64_t age = 0;  // trigger order (smaller = older)
    float mix = -1.f;  // mute/solo ramp gain 0..1 (<0: not rendered yet)
    const AudioBuffer* buf = nullptr;  // identity only, never dereferenced
    int64_t bufFrames = 0;
  };
  // Stolen voices need a slot while they fade, hence twice the cap.
  std::array<Voice, kMaxVoices * 2> voices_{};
  int fadeFrames_;
  uint64_t counter_ = 0;
};

}  // namespace musian
