#include "core/stretch_cache.h"

#include <algorithm>
#include <chrono>
#include <cmath>

#include "core/stretcher.h"

namespace musian {

StretchCache::StretchCache(int sampleRate, ReadyFn onReady, size_t unusedBudget)
    : sampleRate_(sampleRate), onReady_(std::move(onReady)), unusedBudget_(unusedBudget), worker_([this] { run(); }) {}

StretchCache::~StretchCache() { shutdown(); }

int64_t StretchCache::ratioKey(double ratio) { return std::llround(ratio * 1e6); }

void StretchCache::setInUse(const std::vector<Use>& uses) {
  std::set<Key> now;
  for (const auto& [source, ratio] : uses)
    if (source) now.insert({source.get(), ratioKey(ratio)});
  std::lock_guard lk(mu_);
  if (now != inUse_) {
    ++clock_;
    for (const Key& k : inUse_)  // stamp what leaves the set
      if (auto it = cache_.find(k); it != cache_.end()) it->second.lastUsed = clock_;
    inUse_ = std::move(now);
    std::erase_if(jobs_, [&](const Job& j) { return !inUse_.contains({j.source.get(), j.key}); });
    cv_.notify_all();  // waitIdle: the queue may be empty now
  }
  pruneLocked();
}

std::shared_ptr<const AudioBuffer> StretchCache::lookup(const std::shared_ptr<const AudioBuffer>& source,
                                                        double ratio) {
  if (!source) return nullptr;
  const Key k{source.get(), ratioKey(ratio)};
  std::lock_guard lk(mu_);
  inUse_.insert(k);
  // An expired source means the entry belongs to a freed buffer whose address was reused.
  if (auto it = cache_.find(k); it != cache_.end() && !it->second.source.expired()) return it->second.stretched;
  const bool queued = (busy_ && running_ == k) || std::any_of(jobs_.begin(), jobs_.end(), [&](const Job& j) {
                        return j.source == source && j.key == k.second;
                      });
  if (!queued) {
    jobs_.push_back({source, k.second});
    cv_.notify_all();
  }
  return nullptr;
}

void StretchCache::pruneLocked() {
  struct Unused {
    uint64_t lastUsed;
    Key key;
    size_t bytes;
  };
  std::vector<Unused> unused;
  auto evict = [&](std::map<Key, Entry>::iterator it) {
    retired_.push_back(std::move(it->second.stretched));  // freed by collect()
    return cache_.erase(it);
  };
  for (auto it = cache_.begin(); it != cache_.end();) {
    if (it->second.source.expired()) {
      it = evict(it);
      continue;
    }
    if (!inUse_.contains(it->first)) {
      const AudioBuffer& b = *it->second.stretched;
      unused.push_back({it->second.lastUsed, it->first,
                        static_cast<size_t>(b.frames) * static_cast<size_t>(b.channels) * sizeof(float)});
    }
    ++it;
  }
  std::sort(unused.begin(), unused.end(), [](const Unused& a, const Unused& b) { return a.lastUsed > b.lastUsed; });
  std::set<const AudioBuffer*> kept;
  size_t bytes = 0;
  for (const Unused& u : unused) {
    if (!kept.contains(u.key.first) && bytes + u.bytes <= unusedBudget_) {
      kept.insert(u.key.first);
      bytes += u.bytes;
    } else {
      evict(cache_.find(u.key));
    }
  }
}

void StretchCache::collect() {
  std::vector<std::shared_ptr<const AudioBuffer>> dead;
  {
    std::lock_guard lk(mu_);
    if (std::this_thread::get_id() == worker_.get_id()) return;
    dead.swap(retired_);
  }
}  // freed here, outside the lock

int StretchCache::cachedFor(const AudioBuffer* source) const {
  std::lock_guard lk(mu_);
  int n = 0;
  for (const auto& [key, e] : cache_) n += key.first == source ? 1 : 0;
  return n;
}

void StretchCache::run() {
  std::unique_lock lk(mu_);
  for (;;) {
    cv_.wait(lk, [&] { return quit_ || (!paused_ && !jobs_.empty()); });
    if (quit_) return;
    Job job = std::move(jobs_.front());
    jobs_.pop_front();
    busy_ = true;
    running_ = {job.source.get(), job.key};
    lk.unlock();
    auto out = stretchBuffer(*job.source, static_cast<double>(job.key) / 1e6, sampleRate_);
    lk.lock();
    // Nobody needs it any more (edited meanwhile): dropped, a later lookup queues it again.
    const bool wanted = out && inUse_.contains(running_);
    if (wanted) {
      Entry& e = cache_[running_];
      if (e.stretched) retired_.push_back(std::move(e.stretched));
      e = Entry{job.source, out, clock_};
    }
    if (wanted) delivering_ = running_;
    running_ = {nullptr, 0};
    ++jobsRun_;
    lk.unlock();
    job.source.reset();
    if (wanted && onReady_) onReady_();
    lk.lock();
    delivering_ = {nullptr, 0};
    busy_ = false;
    cv_.notify_all();
  }
}

void StretchCache::shutdown() {
  {
    std::lock_guard lk(mu_);
    quit_ = true;
    cv_.notify_all();
  }
  if (worker_.joinable()) worker_.join();
}

void StretchCache::setPaused(bool paused) {
  std::lock_guard lk(mu_);
  paused_ = paused;
  cv_.notify_all();
}

bool StretchCache::waitIdle(int timeoutMs) {
  std::unique_lock lk(mu_);
  return cv_.wait_for(lk, std::chrono::milliseconds(timeoutMs),
                      [&] { return !busy_ && (jobs_.empty() || quit_); });
}

bool StretchCache::pending(const std::vector<Use>& uses) const {
  std::lock_guard lk(mu_);
  return std::any_of(uses.begin(), uses.end(), [&](const Use& u) {
    const Key k{u.first.get(), ratioKey(u.second)};
    return running_ == k || delivering_ == k ||
           std::any_of(jobs_.begin(), jobs_.end(), [&](const Job& j) { return Key{j.source.get(), j.key} == k; });
  });
}

void StretchCache::waitProgress(int timeoutMs) {
  std::unique_lock lk(mu_);
  const int before = jobsRun_;
  cv_.wait_for(lk, std::chrono::milliseconds(timeoutMs), [&] { return quit_ || (jobsRun_ != before && !busy_); });
}

int StretchCache::jobsRun() const {
  std::lock_guard lk(mu_);
  return jobsRun_;
}

}  // namespace musian
