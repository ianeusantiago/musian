#pragma once

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "core/input_bus.h"
#include "io/wav_writer.h"

namespace musian {

inline constexpr uint64_t kMinRecordRoom = uint64_t{100} << 20;  // ~9 min mono at 48 kHz

// Where takes go: `spare` when `folder` cannot be used (empty: no other).
struct RecordPlaces {
  std::filesystem::path folder, spare;
  uint64_t room = kMinRecordRoom, spareRoom = kMinRecordRoom;
  uint64_t maxTakeBytes = 0;  // tests: a write past it fails
};

// One recording pass (Play → Stop). Created on the control thread with its
// take plan; the audio thread drives the phase and pushes blocks into a
// preallocated ring; a writer thread (owned here) streams each take to a
// 32-bit float WAV (<path>.tmp, renamed when the take ends). Files are only
// created once the audio thread has started recording (a cancelled count-in
// leaves nothing on disk).
class Recorder {
 public:
  static constexpr size_t kRingFloats = size_t{1} << 20;  // ~21 s mono at 48 kHz
  static constexpr int kMaxTakes = InputBus::kInserts - 1;
  enum Phase { kArmed, kCountIn, kRecording, kEnded, kCancelled };
  enum State { kIdle = 0, kCountInState = 1, kRecordingState = 2, kFinished = 3, kError = 4 };

  // What the user must hear about at once.
  enum Trouble { kOtherFolder = 1, kFileFailed = 2 };

  struct Take {
    int insert = 0;
    std::string name;            // files are <name>_<n>.wav
    std::filesystem::path path;  // set by the writer when it opens the file, unless given
    int channels = 1;
    int64_t baseOffset = 0;  // latency of the input + compensation (frames), set on the control thread
    int64_t start = 0, offset = 0;  // set by the audio thread at begin()
    bool ok = false;                // writer: file finished and renamed
  };

  Recorder(int sampleRate, int maxBlock, std::vector<Take> takes, std::atomic<int>& state,
           std::atomic<int64_t>& dropped, bool paused, RecordPlaces places = {}, std::atomic<int>* trouble = nullptr);
  ~Recorder();  // ends (or cancels) and joins the writer
  Recorder(const Recorder&) = delete;
  Recorder& operator=(const Recorder&) = delete;

  // Audio thread only (written and read there, so plain fields). The count-in
  // ends exactly on the beat, maybe inside a device callback.
  Phase phase = kArmed;
  int64_t countLeft = 0, countPos = 0;
  double countFpb = 0.0;  // frames per quarter note of the count-in
  int countNum = 4, countDen = 4;  // its signature
  int takeCount() const { return static_cast<int>(takes_.size()); }
  int takeInsert(int k) const { return takes_[static_cast<size_t>(k)].insert; }
  // fill[k] = age of take k's next input frame when the song's first one plays:
  // the frames waiting in the ring + those of this callback already rendered +
  // the latency of the output.
  void begin(int64_t startFrame, const size_t* fill);
  void push(int n, const float* const* L, const float* const* R);
  void end();
  void cancel();

  // Control thread.
  bool done() const { return done_.load(std::memory_order_acquire); }
  bool finishing() const {
    return stopping_.load(std::memory_order_acquire) || end_.load(std::memory_order_acquire) ||
           cancel_.load(std::memory_order_acquire);
  }
  void markStopping() { stopping_.store(true, std::memory_order_release); }  // control: Stop was pushed
  void join();
  const std::vector<Take>& takes() const { return takes_; }  // after done()
  void setPaused(bool p) { paused_.store(p, std::memory_order_release); }
  size_t ringFill() const { return ring_.available(); }
  size_t peakBufferBytes() const { return peakBytes_.load(std::memory_order_acquire); }

 private:
  void run();     // writer thread
  bool openAll();
  bool openIn(const std::filesystem::path& dir);
  void tell(Trouble t);
  void fail();
  bool drain();   // false on I/O error

  int rate_;
  std::vector<Take> takes_;
  std::atomic<int>& state_;
  std::atomic<int64_t>& dropped_;
  RecordPlaces places_;
  std::atomic<int>* trouble_;
  FloatRing ring_;
  std::atomic<bool> stopping_{false}, started_{false}, end_{false}, cancel_{false}, paused_{false}, done_{false};
  std::atomic<size_t> peakBytes_{0};
  // Writer thread.
  std::vector<std::unique_ptr<WavWriter>> writers_;
  std::vector<float> wl_, wr_;
  bool opened_ = false, failed_ = false;
  std::thread thread_;
};

// Whether takes can go to `dir`: 0 yes, 1 it is not there or cannot be written,
// 2 less than `room` bytes free. Leaves nothing behind.
int recordFolderTrouble(const std::filesystem::path& dir, uint64_t room = kMinRecordRoom);

// <Documents>\Musian\Gravações (UTF-8); current directory elsewhere.
std::filesystem::path defaultRecordFolder();

}  // namespace musian
