#include "core/stretch_cache.h"

#include <chrono>
#include <cmath>

#include "core/stretcher.h"

namespace musian {

StretchCache::StretchCache(int sampleRate, ReadyFn onReady)
    : sampleRate_(sampleRate), onReady_(std::move(onReady)), worker_([this] { run(); }) {}

StretchCache::~StretchCache() { shutdown(); }

int64_t StretchCache::ratioKey(double ratio) { return std::llround(ratio * 1e6); }

std::shared_ptr<const AudioBuffer> StretchCache::lookup(const std::shared_ptr<const AudioBuffer>& source,
                                                        double ratio) {
  if (!source) return nullptr;
  const int64_t k = ratioKey(ratio);
  std::lock_guard lk(mu_);
  // Drop entries whose source is gone.
  for (auto it = cache_.begin(); it != cache_.end();)
    it = it->second.source.expired() ? cache_.erase(it) : std::next(it);
  auto it = cache_.find({source.get(), k});
  if (it != cache_.end()) return it->second.stretched;
  // Latest request per source wins: drop queued (not running) jobs for other
  // ratios. A dropped one is requested again by the owner's next refresh.
  bool queued = false;
  for (auto j = jobs_.begin(); j != jobs_.end();) {
    if (j->source != source) { ++j; continue; }
    if (j->key == k) { queued = true; ++j; continue; }
    j = jobs_.erase(j);
  }
  if (!queued) {
    jobs_.push_back({source, k});
    cv_.notify_all();
  }
  return nullptr;
}

void StretchCache::run() {
  std::unique_lock lk(mu_);
  for (;;) {
    cv_.wait(lk, [&] { return quit_ || (!paused_ && !jobs_.empty()); });
    if (quit_) return;
    Job job = std::move(jobs_.front());
    jobs_.pop_front();
    busy_ = true;
    lk.unlock();
    auto out = stretchBuffer(*job.source, static_cast<double>(job.key) / 1e6, sampleRate_);
    lk.lock();
    if (out) cache_[{job.source.get(), job.key}] = Entry{job.source, out};
    ++jobsRun_;
    lk.unlock();
    job.source.reset();
    if (out && onReady_) onReady_();
    lk.lock();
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

int StretchCache::jobsRun() const {
  std::lock_guard lk(mu_);
  return jobsRun_;
}

}  // namespace musian
