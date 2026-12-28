#pragma once

#include <cstdint>
#include <memory>
#include <vector>

#include "core/audio_buffer.h"
#include "core/automation.h"
#include "core/tempo_map.h"

namespace musian {

struct Clip {
  int id = 0;
  // Playable buffer: `source` or its stretch to the project BPM. offset and
  // length are frames of this buffer (rescaled when it is swapped).
  std::shared_ptr<const AudioBuffer> buffer;
  std::shared_ptr<const AudioBuffer> source;  // as decoded
  double originalBpm = 0;                     // 0 = unknown (never stretched)
  int64_t start = 0;   // timeline frame where the clip begins
  int64_t offset = 0;  // first buffer frame played
  int64_t length = 0;  // frames played on the timeline
  float gain = 1.0f;
  bool mute = false;
  // > 0: pattern clip of that pattern id (no buffer; offset/length/start are
  // timeline frames, the pattern loops inside the clip). 0 = audio clip.
  int pattern = 0;
  // > 0: automation clip of that automation id (no buffer; start/length/offset
  // are timeline frames, offset = curve-local frame at the clip start).
  int automation = 0;
  // Tick anchors (control thread only): tick / tickEnd are this clip's start /
  // end in ticks while start == tickFrame / start + length == tickEndFrame;
  // otherwise they are re-derived from the current map before use.
  double tick = 0, tickEnd = 0;
  int64_t tickFrame = -1, tickEndFrame = -1;
};

struct Track {
  int id = 0;
  std::vector<Clip> clips;
  float volume = 1.0f;
  float pan = 0.0f;  // -1 (left) .. +1 (right)
  bool mute = false;
  bool solo = false;
  int insert = 0;  // mixer insert (0 = Master)
};

// The last automation clip of a target that ended before some place.
struct AutoEnd {
  const Clip* clip = nullptr;
  const Automation* automation = nullptr;
};

// Immutable once published; swapped atomically by the owner.
struct TimelineSnapshot {
  std::vector<Track> tracks;
  std::vector<std::shared_ptr<const Automation>> automations;
  uint64_t autoRev = 0;  // another one: the automation clips that sound, or their curves, changed
  std::vector<AutoEnd> autoEnds;  // by Automation::slot; room for the audio thread's Engine::chaseAutomation
  std::shared_ptr<const TempoMap> tempo;   // null = constant project BPM
  std::shared_ptr<const TimeSigMap> sigs;  // null = 4/4
  int panLaw = 0;                          // PanLaw, of tracks, channels and notes
};

// Renders [frame, frame+n) into outL/outR (overwrites). Real-time safe:
// no allocation, locks or I/O. Sums in double; non-finite results become 0.
void renderTimeline(const TimelineSnapshot& snap, int64_t frame, int n, float* outL,
                    float* outR);
// Adds each track into busL/busR[track.insert] (clamped to 0..buses-1; 1..Mixer::kInserts
// buses) instead of overwriting.
void renderTimeline(const TimelineSnapshot& snap, int64_t frame, int n, float* const* busL,
                    float* const* busR, int buses);

}  // namespace musian
