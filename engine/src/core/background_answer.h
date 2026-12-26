#pragma once

#include <atomic>
#include <functional>
#include <optional>
#include <thread>
#include <utility>

namespace musian {

// A slow question asked again and again from one thread that must not wait:
// each next() gives the answer to an earlier one, if it is in, and asks anew.
template <class T>
class BackgroundAnswer {
 public:
  using Ask = std::function<std::optional<T>()>;
  explicit BackgroundAnswer(Ask ask) : ask_(std::move(ask)) {}
  ~BackgroundAnswer() { finish(); }
  BackgroundAnswer(const BackgroundAnswer&) = delete;
  BackgroundAnswer& operator=(const BackgroundAnswer&) = delete;

  std::optional<T> next() {
    if (worker_.joinable() && !done_.load(std::memory_order_acquire)) return std::nullopt;  // still asking
    finish();
    std::optional<T> a = std::exchange(answer_, std::nullopt);
    if (std::exchange(stale_, false)) a.reset();
    done_.store(false, std::memory_order_relaxed);
    worker_ = std::thread([this] {
      answer_ = ask_();
      done_.store(true, std::memory_order_release);
    });
    return a;
  }
  // The answer on its way is older than something the caller knows by now.
  void outdate() { stale_ = worker_.joinable(); }

 private:
  void finish() {
    if (worker_.joinable()) worker_.join();
  }
  Ask ask_;
  std::thread worker_;
  std::atomic<bool> done_{false};
  std::optional<T> answer_;  // the worker's until done_
  bool stale_ = false;
};

}  // namespace musian
