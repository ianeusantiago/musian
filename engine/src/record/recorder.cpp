#include "record/recorder.h"

#include "io/audio_file.h"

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
                   std::atomic<int64_t>& dropped, bool paused, RecordPlaces places, std::atomic<int>* trouble)
    : rate_(sampleRate),
      takes_(std::move(takes)),
      state_(state),
      dropped_(dropped),
      places_(std::move(places)),
      trouble_(trouble),
      ring_(kRingFloats),
      wl_(static_cast<size_t>(maxBlock)),
      wr_(static_cast<size_t>(maxBlock)) {
  if (trouble_) trouble_->store(0, std::memory_order_release);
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

namespace {
bool makeLastFolder(const std::filesystem::path& p) {
  std::error_code ec;
  if (std::filesystem::is_directory(osPath(p), ec)) return true;
  return std::filesystem::is_directory(osPath(p.parent_path()), ec) && std::filesystem::create_directory(osPath(p), ec);
}

std::filesystem::path freeTakePath(const std::filesystem::path& dir, const std::string& name) {
  std::error_code ec;
  for (int n = 1;; ++n) {
    const std::string s = name + "_" + std::to_string(n) + ".wav";
    std::filesystem::path p = dir / std::filesystem::path(std::u8string(s.begin(), s.end())), tmp = p;
    tmp += ".tmp";
    if (!std::filesystem::exists(osPath(p), ec) && !std::filesystem::exists(osPath(tmp), ec)) return p;
  }
}
}  // namespace

bool Recorder::openAll() {
  opened_ = true;
  if (takes_.empty()) return true;  // a pass of notes: no file, no folder
  if (places_.folder.empty()) return openIn({});  // the takes have their paths
  const auto roomy = [](const std::filesystem::path& dir, uint64_t room) {
    std::error_code ec;
    const auto s = std::filesystem::space(osPath(dir), ec);
    return ec || s.available >= room;
  };
  // The last one of the user's folder only: what it was in may be another drive now.
  const bool chosen = places_.spare.empty() ? makeFolders(places_.folder) : makeLastFolder(places_.folder);
  if (chosen && (places_.spare.empty() || roomy(places_.folder, places_.room)) && openIn(places_.folder)) return true;
  if (places_.spare.empty()) return false;
  const bool spare = makeFolders(places_.spare);
  // Little room everywhere: as long as it lasts, where the user wants it.
  if (chosen && !(spare && roomy(places_.spare, places_.spareRoom)) && openIn(places_.folder)) return true;
  if (!spare || !openIn(places_.spare)) return false;
  tell(kOtherFolder);
  return true;
}

// Opens a file for every take, or none.
bool Recorder::openIn(const std::filesystem::path& dir) {
  writers_.clear();  // deletes what a try before opened
  for (size_t k = 0; k < takes_.size(); ++k) {
    Take& t = takes_[k];
    if (!dir.empty()) t.path = freeTakePath(dir, t.name);  // the takes before have their .tmp by now
    auto w = std::make_unique<WavWriter>();
    if (!w->open(t.path, rate_, t.channels, WavWriter::kFloat32)) {
      writers_.clear();
      return false;
    }
    if (places_.maxTakeBytes) w->setMaxDataBytes(places_.maxTakeBytes);
    writers_.push_back(std::move(w));
  }
  return true;
}

void Recorder::tell(Trouble t) {
  if (trouble_) trouble_->fetch_or(t, std::memory_order_acq_rel);
}

void Recorder::fail() {
  failed_ = true;
  tell(kFileFailed);
}

bool Recorder::drain() {
  while (ring_.available() > 0) {
    if (!opened_ && !openAll()) fail();
    const int n = static_cast<int>(ring_.get());
    for (size_t k = 0; k < takes_.size(); ++k) {
      const int ch = takes_[k].channels;
      for (int i = 0; i < n; ++i) {
        wl_[static_cast<size_t>(i)] = ring_.get();
        wr_[static_cast<size_t>(i)] = ch == 2 ? ring_.get() : wl_[static_cast<size_t>(i)];
      }
      // One that fails does not stop the others.
      if (k < writers_.size() && !writers_[k]->write(wl_.data(), wr_.data(), n)) fail();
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
      if (!opened_ && started_.load(std::memory_order_acquire) && !openAll()) fail();
      for (size_t k = 0; k < writers_.size(); ++k) {  // what a file holds is kept and listed even on error
        takes_[k].ok = writers_[k]->finish(true);
        if (!takes_[k].ok) fail();
      }
      done_.store(true, std::memory_order_release);  // before the state: a state of 3 implies done()
      state_.store(failed_ ? kError : kFinished, std::memory_order_release);
      return;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
}

int recordFolderTrouble(const std::filesystem::path& dir, uint64_t room) {
  std::error_code ec;
  std::filesystem::path at = dir;
  if (!std::filesystem::exists(osPath(at), ec)) at = at.parent_path();  // it is made when needed
  if (!std::filesystem::is_directory(osPath(at), ec)) return 1;
#ifdef _WIN32
  const std::wstring name = L"~musian-gravar-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetCurrentThreadId()) + L".tmp";
  const HANDLE h = CreateFileW(osPath(at / name).c_str(), GENERIC_WRITE | DELETE, 0, nullptr, CREATE_ALWAYS,
                               FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr);
  if (h == INVALID_HANDLE_VALUE) return 1;
  CloseHandle(h);
#endif
  const auto s = std::filesystem::space(osPath(at), ec);
  return !ec && s.available < room ? 2 : 0;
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
