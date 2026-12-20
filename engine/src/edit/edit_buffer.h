#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

#include "core/audio_buffer.h"

namespace musian {

// One open audio editor (control thread only). Holds the decoded samples at
// the file's own rate and channel count (1 or 2). Every operation is a splice
// "replace [at, at + old.size) with new" recorded on a bounded undo stack, so
// undo/redo restore bit-identical samples.
class EditBuffer {
 public:
  enum Op { kNormalize = 0, kFadeIn, kFadeOut, kReverse, kGainDb, kSilence, kDelete, kCrop, kOpCount };
  static constexpr double kMaxSeconds = 30.0 * 60.0;
  static constexpr size_t kMaxUndo = 32;
  static constexpr size_t kMaxUndoBytes = size_t{512} << 20;  // the newest step is always kept
  static constexpr double kEdgeXfadeSec = 0.002;
  static constexpr double kNormalizeCeilingDb = -0.1;

  // 0 ok, -1 unreadable, -2 too long.
  int open(const std::string& pathUtf8);
  // Tests: the n-th allocation checkpoint (1-based) throws bad_alloc; 0 off.
  void failAllocForTest(int n) { failAt_ = n; }
  void setMaxUndoBytesForTest(size_t n) { maxUndoBytes_ = n; }
  void setForTest(int rate, std::vector<std::vector<float>> data) {
    rate_ = rate;
    data_ = std::move(data);
    frames_ = static_cast<int64_t>(data_[0].size());
    undo_.clear();
    redo_.clear();
    undoBytes_ = 0;
  }
  int64_t length() const { return frames_; }
  int rate() const { return rate_; }
  int channels() const { return static_cast<int>(data_.size()); }
  const std::vector<float>& channel(int c) const { return data_[static_cast<size_t>(c)]; }

  // Per bin, per channel: min, max over the bin's frames of [from, to). Bins
  // narrower than a frame take the frame under them. bins written, -1 bad args.
  int peaks(int64_t from, int64_t to, float* outMinMax, int bins) const;
  // 0 ok, -1 bad range/op/param, -4 out of memory (buffer and history
  // unchanged: every op, undo and redo is strongly exception-safe).
  int apply(int op, int64_t from, int64_t to, float param);
  bool canUndo() const { return !undo_.empty(); }
  bool canRedo() const { return !redo_.empty(); }
  int undo();  // 0 / -1 nothing to undo / -4 out of memory (unchanged)
  int redo();
  size_t undoDepth() const { return undo_.size(); }
  size_t undoBytes() const { return undoBytes_; }
  // Float-32 WAV, written to <path>.tmp then renamed. 0 ok, -1 I/O error.
  int save(const std::filesystem::path& path) const;
  // Copy of [from, to) (shares nothing with this buffer).
  std::shared_ptr<const AudioBuffer> copyRange(int64_t from, int64_t to) const;

 private:
  using Planes = std::vector<std::vector<float>>;
  // Splice record: replacing [at, at + len) of the buffer by seg and keeping
  // what was there in seg turns the step into its inverse (undo <-> redo).
  struct Step {
    int64_t at = 0;
    size_t len = 0;
    Planes seg;  // per channel
    size_t bytes() const;
  };
  int64_t edgeXfade() const;
  void checkpoint() const;
  void exchange(Step& st);  // strong guarantee; len is left for the caller
  void exchangeInto(Step&& st, std::deque<Step>& dst);
  void trimUndo() noexcept;
  size_t maxUndoBytes_ = kMaxUndoBytes;
  mutable int failAt_ = 0;

  int rate_ = 0;
  int64_t frames_ = 0;
  std::vector<std::vector<float>> data_;
  std::deque<Step> undo_, redo_;
  size_t undoBytes_ = 0;
};

}  // namespace musian
