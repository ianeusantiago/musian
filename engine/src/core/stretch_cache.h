#pragma once

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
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
//
// Retention: the owner declares the (source, ratio) pairs its items need with
// setInUse(); those are never evicted and their queued jobs never dropped, so
// any number of ratios per source settles. Unused entries are a bounded
// convenience (toggling back is instant): the newest one per source, and at
// most `unusedBudget` bytes in total, oldest evicted first.
class StretchCache {
 public:
  using ReadyFn = std::function<void()>;
  using Use = std::pair<std::shared_ptr<const AudioBuffer>, double>;  // source, ratio
  static constexpr size_t kUnusedBudget = size_t{256} << 20;
  StretchCache(int sampleRate, ReadyFn onReady, size_t unusedBudget = kUnusedBudget);
  ~StretchCache();
  StretchCache(const StretchCache&) = delete;
  StretchCache& operator=(const StretchCache&) = delete;

  // Replaces the in-use set: drops queued jobs nobody needs any more and
  // evicts unused entries over the limits.
  void setInUse(const std::vector<Use>& uses);
  // The pair joins the in-use set until the next setInUse().
  std::shared_ptr<const AudioBuffer> lookup(const std::shared_ptr<const AudioBuffer>& source, double ratio);
  // True while a job of one of these pairs is queued, running or being handed
  // to the owner. A stretch that failed is not pending.
  bool pending(const std::vector<Use>& uses) const;
  void waitProgress(int timeoutMs);  // returns once a job finished, or at the timeout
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
    uint64_t lastUsed = 0;  // clock_ when last in use
  };
  struct Job {
    std::shared_ptr<const AudioBuffer> source;
    int64_t key = 0;
  };
  static int64_t ratioKey(double ratio);
  void run();
  void pruneLocked();

  int sampleRate_;
  ReadyFn onReady_;
  size_t unusedBudget_;
  mutable std::mutex mu_;
  std::condition_variable cv_;
  std::map<Key, Entry> cache_;
  std::deque<Job> jobs_;
  std::set<Key> inUse_;
  Key running_{nullptr, 0};  // the job being stretched
  Key delivering_{nullptr, 0};  // finished, onReady running
  uint64_t clock_ = 0;
  std::vector<std::shared_ptr<const AudioBuffer>> retired_;
  bool busy_ = false, paused_ = false, quit_ = false;
  int jobsRun_ = 0;
  std::thread worker_;
};

}  // namespace musian
