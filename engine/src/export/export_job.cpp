#include "export/export_job.h"

#include "io/audio_file.h"

#include <algorithm>
#include <cmath>
#include <set>

namespace musian {

ExportJob::ExportJob(Host& host, Options opt) : host_(host), opt_(std::move(opt)) {}

ExportJob::~ExportJob() { cancel(); }

void ExportJob::start() {
  state_.store(kRunning, std::memory_order_release);
  th_ = std::thread([this] { run(); });
}

void ExportJob::cancel() {
  cancel_.store(true, std::memory_order_release);
  join();
}

void ExportJob::join() {
  if (th_.joinable()) th_.join();
}

std::vector<std::string> ExportJob::files() const {
  std::lock_guard lk(filesMu_);
  return files_;
}

std::string ExportJob::sanitizeName(const std::string& name) {
  std::string s;
  for (unsigned char c : name) s += (c < 32 || std::string("<>:\"/\\|?*").find(static_cast<char>(c)) != std::string::npos)
                                         ? '_'
                                         : static_cast<char>(c);
  while (!s.empty() && (s.back() == '.' || s.back() == ' ')) s.pop_back();
  while (!s.empty() && s.front() == ' ') s.erase(s.begin());
  return s;
}

namespace {
std::string utf8(const std::filesystem::path& p) {
  const auto u = p.u8string();
  return std::string(u.begin(), u.end());
}
std::filesystem::path fromUtf8(const std::string& s) {
  return std::filesystem::path(std::u8string(s.begin(), s.end()));
}
}  // namespace

void ExportJob::run() {
  host_.exportPrepare(opt_.range, cancel_);
  if (cancel_.load(std::memory_order_acquire)) {
    state_.store(kCancelled, std::memory_order_release);
    return;
  }
  const int sr = host_.exportSampleRate();
  const int64_t range = host_.exportBegin(opt_.range);
  const auto fail = [&](int st) {
    host_.exportEnd();
    state_.store(st, std::memory_order_release);
  };
  if (range <= 0) return fail(kError);

  // Writers: [0] Master (or the single file), [i] insert i when splitting. An
  // insert's file is opened at its first sound: the unused ones cost no disk.
  const int count = opt_.split ? 1 + kInserts : 1;
  std::vector<std::unique_ptr<WavWriter>> w;
  std::vector<std::filesystem::path> paths;
  std::filesystem::path stem = opt_.path.parent_path() / opt_.path.stem();
  std::set<std::string> used{"master"};
  for (int i = 0; i < count; ++i) {
    std::filesystem::path p = opt_.path;
    if (opt_.split) {
      std::string name = "Master";
      if (i > 0) {
        name = sanitizeName(host_.exportInsertName(i));
        if (name.empty()) name = "Insert " + std::to_string(i);
        std::string lower = name;
        for (char& c : lower) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        if (!used.insert(lower).second) name += " (" + std::to_string(i) + ")";
      }
      p = stem;
      p += fromUtf8("_" + name + ".wav");
    }
    paths.push_back(std::move(p));
    w.push_back(std::make_unique<WavWriter>());
  }
  const auto open = [&](int i) {
    return w[static_cast<size_t>(i)]->open(paths[static_cast<size_t>(i)], sr, opt_.channels, opt_.format,
                                           0x2545F491u + 0x9E3779B9u * static_cast<uint32_t>(i));
  };
  if (!open(0)) return fail(kError);

  std::vector<float> ML(kBlock), MR(kBlock);
  const std::vector<float> zeros(kBlock, 0.f);
  const float* insL[kInserts] = {};
  const float* insR[kInserts] = {};
  const int64_t tailMax = opt_.cutTail ? 0 : static_cast<int64_t>(kTailMaxSec * sr);
  const int64_t quietNeed = std::max<int64_t>(1, static_cast<int64_t>(kTailQuietSec * sr));
  int64_t done = 0, quiet = 0, dueBefore = 0;
  bool ok = true;
  for (;;) {
    if (cancel_.load(std::memory_order_acquire)) {
      w.clear();  // aborts: temporary files deleted
      return fail(kCancelled);
    }
    const bool inRange = done < range;
    int64_t left = inRange ? range - done : range + tailMax - done;
    if (left <= 0) break;
    const int n = static_cast<int>(std::min<int64_t>(left, kBlock));
    host_.exportRender(n, inRange, ML.data(), MR.data(), insL, insR);
    int keep = n;
    bool stop = false;
    // Tail: stop once Master stayed under -90 dBFS for 200 ms, longer while
    // something is still to come. What was due before this block may sound
    // inside it, so that window holds until it does. A channel echo restarts
    // the count.
    const Host::Tail tail = done + n < range ? Host::Tail{} : host_.exportTail();
    if (!inRange) {
      const int64_t after = std::max(quietNeed, tail.silence);
      int64_t need = std::max(after, dueBefore);
      for (int f = 0; f < n; ++f) {
        const bool loud = std::fabs(ML[f]) >= kTailQuiet || std::fabs(MR[f]) >= kTailQuiet;
        quiet = loud || f == tail.echoAt ? 0 : quiet + 1;
        if (quiet == 0 && f >= tail.echoAt) need = after;
        if (quiet >= need) {
          keep = f + 1;
          stop = true;
          break;
        }
      }
      // A held sound that just ended may still be inside a look-ahead or a chorus (at most 53 ms).
      if (dueBefore == Host::kHold && tail.silence != Host::kHold)
        quiet = std::min(quiet, quietNeed - std::max(1, sr / 15));
    }
    dueBefore = tail.silence;
    // Effects after it may hold an echo back: the 200 ms start once none is due.
    if (tail.silence > 0 && tail.silence != Host::kHold) quiet = 0;
    ok = w[0]->write(ML.data(), MR.data(), keep);
    for (int i = 1; ok && i < count; ++i) {
      const float* L = insL[i - 1];
      const float* R = insR[i - 1];
      WavWriter& x = *w[static_cast<size_t>(i)];
      if (!x.isOpen()) {
        const auto sounds = [keep](const float* p) { return std::any_of(p, p + keep, [](float v) { return v != 0.f; }); };
        if (!sounds(L) && !sounds(R)) continue;
        ok = open(i);  // and catches up on the silence so far
        for (int64_t at = 0; ok && at < done && !cancel_.load(std::memory_order_acquire); at += kBlock)
          ok = x.write(zeros.data(), zeros.data(), static_cast<int>(std::min<int64_t>(kBlock, done - at)));
      }
      ok = ok && x.write(L, R, keep);
    }
    if (!ok) break;
    size_t bytes = 0;
    for (auto& x : w) bytes += x->bufferBytes();
    peakBuf_.store(std::max(peakBuf_.load(std::memory_order_relaxed), bytes), std::memory_order_release);
    done += keep;
    progress_.store(static_cast<float>(std::min(1.0, static_cast<double>(done) / static_cast<double>(range)) * 0.99),
                    std::memory_order_release);
    if (stop) break;
  }
  if (!ok) {
    w.clear();
    return fail(kError);
  }
  if (cancel_.load(std::memory_order_acquire)) {  // cancel arrived after the last block
    w.clear();
    return fail(kCancelled);
  }
  host_.exportEnd();
  std::vector<std::string> out;
  for (int i = 0; i < count; ++i) {
    WavWriter& x = *w[static_cast<size_t>(i)];
    if (!x.isOpen()) continue;  // silent insert: no file
    if (!x.finish()) ok = false;
    else out.push_back(utf8(x.path()));
  }
  if (!ok) {
    std::error_code ec;
    for (const auto& s : out) std::filesystem::remove(osPath(fromUtf8(s)), ec);
    state_.store(kError, std::memory_order_release);
    return;
  }
  {
    std::lock_guard lk(filesMu_);
    files_ = std::move(out);
  }
  progress_.store(1.f, std::memory_order_release);
  state_.store(kDone, std::memory_order_release);
}

}  // namespace musian
