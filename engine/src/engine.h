#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "core/spsc_queue.h"
#include "core/timeline.h"
#include "core/transport.h"
#include "platform/audio_device.h"

namespace musian {

// Engine facade. Control-thread methods are serialized by the caller and also
// guarded by a mutex the audio thread never touches. render() is real-time
// safe and is shared by the device callback and offline rendering.
class Engine {
 public:
  static constexpr int kMaxBlock = 4096;
  static constexpr int kUnknownTrack = -100;

  explicit Engine(int sampleRate);
  ~Engine();
  Engine(const Engine&) = delete;
  Engine& operator=(const Engine&) = delete;

  // Control thread.
  int startDevice();
  void stopDevice();
  int addTrack();
  int loadClip(int trackId, const std::string& path, int64_t start);
  int moveClip(int clipId, int trackId, int64_t start);
  int removeClip(int clipId);
  int64_t clipLength(int clipId);
  int clipPeaks(int clipId, float* outMinMax, int bins);
  void setTrackVolume(int trackId, float v);
  void setTrackPan(int trackId, float p);
  void setTrackMute(int trackId, bool m);
  void setTrackSolo(int trackId, bool s);
  void play();
  void stop();
  int setBpm(double bpm);
  int setLoop(int64_t s, int64_t e, bool enabled);
  int64_t position() const { return position_.load(std::memory_order_acquire); }
  void masterPeak(float* l, float* r);

  // Audio thread (or the offline caller). Any frame count.
  void render(float* outInterleaved, int frames);

 private:
  enum class CmdType { Play, Stop, Bpm, Loop };
  struct Command {
    CmdType type = CmdType::Play;
    double bpm = 0;
    int64_t s = 0, e = 0;
    bool enabled = false;
  };

  Track* findTrack(int id);
  Clip* findClip(int id, Track** owner = nullptr);
  void publishLocked();  // copy model_ into a new snapshot and try to publish
  void flushLocked();    // free retired snapshots, retry pending publish
  void pushCommand(const Command& c);
  void renderBlock(float* out, int frames);

  int sampleRate_;
  std::mutex mu_;
  TimelineSnapshot model_;
  int nextTrackId_ = 1;
  int nextClipId_ = 1;
  TimelineSnapshot* pending_ = nullptr;
  std::vector<Command> pendingCmds_;
  std::unique_ptr<AudioDevice> device_;

  SpscQueue<TimelineSnapshot*, 64> publishQ_;
  SpscQueue<TimelineSnapshot*, 128> retireQ_;
  SpscQueue<Command, 256> cmdQ_;

  // Audio-thread state.
  TimelineSnapshot* current_ = nullptr;
  Transport transport_;
  std::vector<float> scratchL_, scratchR_;

  std::atomic<int64_t> position_{0};
  std::atomic<float> peakL_{0.f}, peakR_{0.f};
};

}  // namespace musian
