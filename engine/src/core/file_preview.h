#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace musian {

// Plays one audio file at a time for the Browser. Each request gets a Voice:
// a worker thread opens, decodes and resamples the file into the voice's ring
// (about 2.7 s at 48 kHz) and the audio thread drains it. A request that waits
// on a dead drive blocks only its own worker, not the next request.
class FilePreview {
 public:
  explicit FilePreview(int sampleRate);
  ~FilePreview();
  FilePreview(const FilePreview&) = delete;
  FilePreview& operator=(const FilePreview&) = delete;

  // Control thread. play: 0, or -1 bad arguments.
  int play(const std::string& pathUtf8, float gain);
  void stop();
  int setGain(float gain);
  // Stops, forgets a request still waiting, and waits until the renderer has
  // faded what sounds (100 ms at most: it may not be running).
  void fadeOut();
  double pos();  // see musian_preview_file_pos; also frees finished voices
  // No render may be in flight or follow. Workers stuck on a drive are left
  // behind (they own their voice).
  void shutdown();

  // Renderer thread: adds n frames into the interleaved stereo `out`.
  void render(float* out, int n, float masterLevel);
  void drop();         // ends every voice at once (export hand-over)
  void dropStopped();  // those that were only left to fade (device start)

  size_t heldForTest();
  // Sleep per decoded chunk (2048 frames), for every worker.
  static void setDecodeDelayForTest(int ms);
  size_t bytesForTest();

 private:
  struct Voice;
  struct Item {
    std::shared_ptr<Voice> voice;
    std::thread worker;
  };
  static constexpr int kSlots = 8;
  static constexpr size_t kMaxWorkers = 8;

  static void work(Voice& v, int rate);
  void collectLocked();  // joins what ended, then starts the waiting request
  void startLocked(std::shared_ptr<Voice> v);
  void retireLocked();

  const int rate_;
  const int fade_;  // frames
  std::mutex mu_;   // control threads
  std::vector<Item> items_;
  std::shared_ptr<Voice> last_;        // the latest request
  std::shared_ptr<Voice> waiting_;     // it, until a worker is free
  std::atomic<Voice*> next_{nullptr};  // mailbox to the renderer
  std::array<Voice*, kSlots> slots_{};  // renderer
};

// See musian_file_overview.
int fileOverview(const std::string& pathUtf8, float* outMinMax, int bins, int* rate, int* channels, int64_t* frames,
                 const int32_t* cancel);

}  // namespace musian
