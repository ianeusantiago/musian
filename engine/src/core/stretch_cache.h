#pragma once

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>
#include <vector>

#include "core/audio_buffer.h"

namespace musian {

// Stretched buffers keyed by (source buffer, ratio), built on a worker
// thread. lookup() never blocks on stretching: on a miss it queues a job and
// returns nullptr. When a job finishes, `onReady` runs on the worker thread
// (with no cache lock held) so the owner can swap the playable buffer into a
// new snapshot. Lock order: the owner's lock, then the cache's.
class StretchCache {
 public:
  using ReadyFn = std::function<void()>;
  StretchCache(int sampleRate, ReadyFn onReady);
  ~StretchCache();
  StretchCache(const StretchCache&) = delete;
  StretchCache& operator=(const StretchCache&) = delete;

  std::shared_ptr<const AudioBuffer> lookup(const std::shared_ptr<const AudioBuffer>& source, double ratio);
  void shutdown();                  // stop and join the worker (idempotent)
  void setPaused(bool paused);      // tests: hold jobs in the queue
  bool waitIdle(int timeoutMs);     // queue empty and no job (or onReady) running
  int jobsRun() const;
  // Frees pruned buffers; a no-op on the worker thread, so they are freed by
  // the owner's control thread.
  void collect();
  int cachedFor(const AudioBuffer* source) const;  // tests

 private:
  using Key = std::pair<const AudioBuffer*, int64_t>;
  struct Entry {
    std::weak_ptr<const AudioBuffer> source;  // detects pointer reuse
    std::shared_ptr<const AudioBuffer> stretched;
  };
  struct Job {
    std::shared_ptr<const AudioBuffer> source;
    int64_t key = 0;
  };
  static int64_t ratioKey(double ratio);
  void run();
  void pruneLocked(const AudioBuffer* source);

  static constexpr size_t kKeep = 2;  // current + previous ratio per source

  int sampleRate_;
  ReadyFn onReady_;
  mutable std::mutex mu_;
  std::condition_variable cv_;
  std::map<Key, Entry> cache_;
  std::deque<Job> jobs_;
  std::map<const AudioBuffer*, std::deque<int64_t>> recent_;  // newest first
  std::vector<std::shared_ptr<const AudioBuffer>> retired_;
  bool busy_ = false, paused_ = false, quit_ = false;
  int jobsRun_ = 0;
  std::thread worker_;
};

}  // namespace musian
