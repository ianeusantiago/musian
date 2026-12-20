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
  // Undo memory cap; a step that alone exceeds it is dropped too (no undo).
  static constexpr size_t kMaxUndoBytes = size_t{512} << 20;
  static constexpr double kEdgeXfadeSec = 0.002;
  static constexpr double kNormalizeCeilingDb = -0.1;

  // 0 ok, -1 unreadable, -2 too long.
  int open(const std::string& pathUtf8);
  // Tests: the n-th allocation checkpoint (1-based) throws bad_alloc; 0 off.
  void failAllocForTest(int n) { failAt_ = n; }
  void setMaxUndoBytesForTest(size_t n) { maxUndoBytes_ = n; }
  void setForTest(int rate, std::vector<std::vector<float>> data) {
    rate_ = rate;
    auto b = std::make_shared<AudioBuffer>();
    b->channels = static_cast<int>(data.size());
    b->frames = static_cast<int64_t>(data[0].size());
    b->data = std::move(data);
    buf_ = std::move(b);
    frames_ = buf_->frames;
    undo_.clear();
    redo_.clear();
    undoBytes_ = 0;
  }
  int64_t length() const { return frames_; }
  int rate() const { return rate_; }
  int channels() const { return buf_ ? static_cast<int>(buf_->data.size()) : 0; }
  const std::vector<float>& channel(int c) const { return buf_->data[static_cast<size_t>(c)]; }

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
  // The current samples, shared (no copy). Copy-on-write: the next edit
  // while a holder (a preview) still has it clones the planes once first.
  std::shared_ptr<const AudioBuffer> shared() const { return buf_; }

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
  void unshare();  // clone the planes if a snapshot still holds them
  size_t maxUndoBytes_ = kMaxUndoBytes;
  mutable int failAt_ = 0;

  int rate_ = 0;
  int64_t frames_ = 0;
  std::shared_ptr<AudioBuffer> buf_;
  std::deque<Step> undo_, redo_;
  size_t undoBytes_ = 0;
};

}  // namespace musian
