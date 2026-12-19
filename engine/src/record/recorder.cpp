#include "record/recorder.h"

#include <algorithm>
#include <chrono>
#include <system_error>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <knownfolders.h>
#include <shlobj.h>
#endif

namespace musian {

Recorder::Recorder(int sampleRate, int maxBlock, std::vector<Take> takes, std::atomic<int>& state,
                   std::atomic<int64_t>& dropped, bool paused)
    : rate_(sampleRate),
      takes_(std::move(takes)),
      state_(state),
      dropped_(dropped),
      ring_(kRingFloats),
      wl_(static_cast<size_t>(maxBlock)),
      wr_(static_cast<size_t>(maxBlock)) {
  paused_.store(paused);
  thread_ = std::thread([this] { run(); });
}

Recorder::~Recorder() {
  if (!started_.load(std::memory_order_acquire)) cancel_.store(true, std::memory_order_release);
  end_.store(true, std::memory_order_release);
  paused_.store(false, std::memory_order_release);
  join();
}

void Recorder::join() {
  if (thread_.joinable()) thread_.join();
}

void Recorder::begin(int64_t startFrame, const size_t* fill) {
  for (size_t k = 0; k < takes_.size(); ++k) {
    takes_[k].start = startFrame;
    takes_[k].offset = std::max<int64_t>(0, takes_[k].baseOffset + static_cast<int64_t>(fill[k]));
  }
  phase = kRecording;
  state_.store(kRecordingState, std::memory_order_release);
  started_.store(true, std::memory_order_release);
}

void Recorder::push(int n, const float* const* L, const float* const* R) {
  size_t need = 1;
  for (const Take& t : takes_) need += static_cast<size_t>(n) * static_cast<size_t>(t.channels);
  if (ring_.freeSpace() < need) {
    dropped_.fetch_add(n, std::memory_order_acq_rel);
    return;
  }
  ring_.put(static_cast<float>(n));
  for (size_t k = 0; k < takes_.size(); ++k) {
    const float* l = L[k];
    const float* r = R[k];
    if (takes_[k].channels == 2)
      for (int i = 0; i < n; ++i) {
        ring_.put(l[i]);
        ring_.put(r[i]);
      }
    else
      for (int i = 0; i < n; ++i) ring_.put(l[i]);
  }
  ring_.publish();
}

void Recorder::end() {
  phase = kEnded;
  end_.store(true, std::memory_order_release);
}

void Recorder::cancel() {
  phase = kCancelled;
  state_.store(kIdle, std::memory_order_release);
  cancel_.store(true, std::memory_order_release);
}

bool Recorder::openAll() {
  opened_ = true;
  std::error_code ec;
  for (const Take& t : takes_) {
    std::filesystem::create_directories(t.path.parent_path(), ec);
    auto w = std::make_unique<WavWriter>();
    if (!w->open(t.path, rate_, t.channels, WavWriter::kFloat32)) return false;
    writers_.push_back(std::move(w));
  }
  return true;
}

bool Recorder::drain() {
  while (ring_.available() > 0) {
    if (!opened_ && !openAll()) failed_ = true;
    const int n = static_cast<int>(ring_.get());
    for (size_t k = 0; k < takes_.size(); ++k) {
      const int ch = takes_[k].channels;
      for (int i = 0; i < n; ++i) {
        wl_[static_cast<size_t>(i)] = ring_.get();
        wr_[static_cast<size_t>(i)] = ch == 2 ? ring_.get() : wl_[static_cast<size_t>(i)];
      }
      if (!failed_ && !writers_[k]->write(wl_.data(), wr_.data(), n)) failed_ = true;
    }
  }
  size_t bytes = ring_.capacityBytes() + (wl_.capacity() + wr_.capacity()) * sizeof(float);
  for (const auto& w : writers_) bytes += w->bufferBytes();
  if (bytes > peakBytes_.load(std::memory_order_relaxed)) peakBytes_.store(bytes, std::memory_order_release);
  return !failed_;
}

void Recorder::run() {
  for (;;) {
    if (cancel_.load(std::memory_order_acquire)) {
      for (auto& w : writers_) w->abort();
      done_.store(true, std::memory_order_release);
      return;
    }
    const bool ending = end_.load(std::memory_order_acquire);  // read before draining: every block pushed before end() is seen
    const bool paused = paused_.load(std::memory_order_acquire);
    if (!paused) drain();
    if (ending && !paused) {
      if (!opened_ && started_.load(std::memory_order_acquire) && !openAll()) failed_ = true;
      for (size_t k = 0; k < writers_.size(); ++k) {  // a take that finishes is kept and listed even on error
        if (failed_ && !writers_[k]->isOpen()) continue;
        takes_[k].ok = writers_[k]->finish();
        if (!takes_[k].ok) failed_ = true;
      }
      done_.store(true, std::memory_order_release);  // before the state: a state of 3 implies done()
      state_.store(failed_ ? kError : kFinished, std::memory_order_release);
      return;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
}

std::filesystem::path defaultRecordFolder() {
  std::filesystem::path base;
#ifdef _WIN32
  PWSTR p = nullptr;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Documents, 0, nullptr, &p)) && p) base = p;
  if (p) CoTaskMemFree(p);
#endif
  if (base.empty()) {
    std::error_code ec;
    base = std::filesystem::current_path(ec);
  }
  return base / "Musian" / std::filesystem::path(u8"Grava\u00e7\u00f5es");
}

}  // namespace musian
