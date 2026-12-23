#pragma once

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "core/mixer.h"
#include "io/wav_writer.h"

namespace musian {

// Offline export (Ctrl+R). Runs on its own worker thread: renders through the
// Host block by block and streams the result to WAV files (bounded buffers,
// one block per file). Progress/state are atomics polled by the control thread.
class ExportJob {
 public:
  enum State : int { kIdle = 0, kRunning = 1, kDone = 2, kCancelled = 3, kError = 4 };
  static constexpr int kBlock = 4096;
  static constexpr int kInserts = Mixer::kInserts - 1;  // inserts 1..64 (split files)
  static constexpr double kTailMaxSec = 10.0;
  static constexpr double kTailQuietSec = 0.2;
  static constexpr float kTailQuiet = 3.1622776e-5f;  // -90 dBFS

  struct Options {
    std::filesystem::path path;
    WavWriter::Format format = WavWriter::kPcm16;
    int channels = 2;
    int range = 0;  // 0 song, 1 pattern
    bool cutTail = false;
    bool split = false;
  };

  // Called on the worker thread only, in order prepare, begin, render*, end.
  class Host {
   public:
    virtual ~Host() = default;
    virtual int exportSampleRate() = 0;
    // Waits, with the live output still running, until what the range plays is
    // ready (time stretches); returns early once `cancel` is set.
    virtual void exportPrepare(int range, const std::atomic<bool>& cancel) = 0;
    // Takes over rendering (live output goes silent) and prepares the range;
    // returns its length in frames (<= 0: nothing to export).
    virtual int64_t exportBegin(int range) = 0;
    // n <= kBlock frames. events false = tail (no new notes/clips). Fills the
    // Master planes and points ins[0..63] at inserts 1..64 post-fader output.
    virtual void exportRender(int n, bool events, float* masterL, float* masterR, const float** insL,
                              const float** insR) = 0;
    // Tail state after the last render. silence: frames of silence to sit
    // through because a Delay echo is still due (0 = none), kHold = go on
    // whatever the silence (a channel echo is scheduled, a note is still
    // rising, a sample still plays). echoAt: frame of that render where the
    // last channel echo started, -1 = none.
    static constexpr int64_t kHold = std::numeric_limits<int64_t>::max();
    struct Tail {
      int64_t silence = 0;
      int echoAt = -1;
    };
    virtual Tail exportTail() = 0;
    virtual void exportEnd() = 0;  // restores the live state
    virtual std::string exportInsertName(int insert) = 0;  // 1..64
  };

  ExportJob(Host& host, Options opt);
  ~ExportJob();  // cancels and joins
  ExportJob(const ExportJob&) = delete;
  ExportJob& operator=(const ExportJob&) = delete;

  void start();
  void cancel();  // stops within one block, deletes partial files, joins
  void join();
  int state() const { return state_.load(std::memory_order_acquire); }
  float progress() const { return progress_.load(std::memory_order_acquire); }
  std::vector<std::string> files() const;  // UTF-8 paths, after kDone
  size_t peakBufferBytes() const { return peakBuf_.load(std::memory_order_acquire); }

  static std::string sanitizeName(const std::string& name);

 private:
  void run();

  Host& host_;
  Options opt_;
  std::thread th_;
  std::atomic<int> state_{kIdle};
  std::atomic<float> progress_{0.f};
  std::atomic<bool> cancel_{false};
  std::atomic<size_t> peakBuf_{0};
  mutable std::mutex filesMu_;
  std::vector<std::string> files_;
};

}  // namespace musian
