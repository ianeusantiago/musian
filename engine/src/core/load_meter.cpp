#include "core/load_meter.h"

#include <algorithm>
#include <bit>
#include <chrono>

namespace musian {

int64_t LoadMeter::steadyNow() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

LoadMeter::LoadMeter(int sampleRate) : nsPerFrame_(1e9 / sampleRate), windowFrames_(std::max(1, sampleRate / 2)) {}

LoadMeter::Cpu LoadMeter::cpu() const {
  Cpu c;
  c.late = late_.load(std::memory_order_relaxed);
  if (!running()) return c;
  c.average = average_.load(std::memory_order_relaxed);
  c.peak = peakOut_.load(std::memory_order_relaxed);
  return c;
}

float LoadMeter::channel(int id) const {
  const int n = nChannelsOut_.load(std::memory_order_acquire);
  for (int k = 0; k < n; ++k) {
    const uint64_t v = channelOut_[static_cast<size_t>(k)].load(std::memory_order_relaxed);
    if (static_cast<int>(v >> 32) == id) return std::bit_cast<float>(static_cast<uint32_t>(v));
  }
  return 0.f;
}

void LoadMeter::addChannel(int id, int64_t ns) {
  if (lastChannel_ >= nChannels_ || channelNs_[static_cast<size_t>(lastChannel_)].id != id) {
    int k = 0;
    while (k < nChannels_ && channelNs_[static_cast<size_t>(k)].id != id) ++k;
    if (k == kChannels) return;
    if (k == nChannels_) channelNs_[static_cast<size_t>(nChannels_++)] = {id, 0};
    lastChannel_ = k;
  }
  channelNs_[static_cast<size_t>(lastChannel_)].ns += ns;
}

void LoadMeter::publish(double windowNs) {
  const auto load = [windowNs](int64_t ns) { return windowNs > 0.0 ? static_cast<float>(static_cast<double>(ns) / windowNs) : 0.f; };
  for (int k = 0; k < nChannels_; ++k) {
    const ChannelNs& c = channelNs_[static_cast<size_t>(k)];
    channelOut_[static_cast<size_t>(k)].store(static_cast<uint64_t>(static_cast<uint32_t>(c.id)) << 32 | std::bit_cast<uint32_t>(load(c.ns)),
                                              std::memory_order_relaxed);
  }
  nChannelsOut_.store(windowNs > 0.0 ? nChannels_ : 0, std::memory_order_release);
  nChannels_ = lastChannel_ = 0;
  for (size_t i = 0; i < insertNs_.size(); ++i) {
    insertOut_[i].store(load(insertNs_[i]), std::memory_order_relaxed);
    insertNs_[i] = 0;
  }
}

bool LoadMeter::begin() {
  const bool want = detail_.load(std::memory_order_acquire), changed = want != on_;
  if (changed) {  // the detail and its window start together
    on_ = want;
    publish(0.0);
    frames_ = busy_ = 0;
    lastPeak_ = std::max(lastPeak_, peak_);
    peak_ = 0.f;
  }
  start_ = now();
  return changed;
}

double LoadMeter::end(int frames) {
  const int64_t t = now(), busy = t - start_;
  const double lasts = frames * nsPerFrame_;
  if (static_cast<double>(busy) > lasts) late_.fetch_add(1, std::memory_order_relaxed);
  peak_ = std::max(peak_, static_cast<float>(static_cast<double>(busy) / lasts));
  busy_ += busy;
  frames_ += frames;
  double window = 0.0;
  if (frames_ >= windowFrames_) {
    window = static_cast<double>(frames_) * nsPerFrame_;
    average_.store(static_cast<float>(static_cast<double>(busy_) / window), std::memory_order_relaxed);
    peakOut_.store(std::max(peak_, lastPeak_), std::memory_order_relaxed);
    lastPeak_ = peak_;
    peak_ = 0.f;
    frames_ = busy_ = 0;
    if (on_) publish(window);
  }
  lastEnd_.store(t, std::memory_order_release);
  return on_ ? window : 0.0;
}

}  // namespace musian
