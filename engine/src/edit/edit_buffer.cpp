#include "edit/edit_buffer.h"

#include <algorithm>
#include <cmath>
#include <new>

#include "io/audio_file.h"
#include "io/wav_writer.h"

namespace musian {
namespace {

constexpr double kHalfPi = 1.57079632679489661923;

// Equal-power edge gain for frame i of an n-frame ramp rising 0 -> 1
// (sample-centred, never exactly 0 or 1 so a 1-frame ramp is well defined).
inline float rampUp(int64_t i, int64_t n) {
  return static_cast<float>(std::sin((static_cast<double>(i) + 0.5) / static_cast<double>(n) * kHalfPi));
}
inline float rampDown(int64_t i, int64_t n) {
  return static_cast<float>(std::cos((static_cast<double>(i) + 0.5) / static_cast<double>(n) * kHalfPi));
}

}  // namespace

size_t EditBuffer::Step::bytes() const {
  size_t n = 0;
  for (const auto& c : before) n += c.size() * sizeof(float);
  for (const auto& c : after) n += c.size() * sizeof(float);
  return n;
}

int EditBuffer::open(const std::string& pathUtf8) {
  LoadResult r = loadAudioFileNative(pathUtf8, kMaxSeconds);
  if (r.error == LoadError::TooLong) return -2;
  if (r.error != LoadError::None || !r.buffer || r.sourceRate <= 0) return -1;
  rate_ = r.sourceRate;
  frames_ = r.buffer->frames;
  data_ = r.buffer->data;  // the loader's buffer is ours alone; copy once
  undo_.clear();
  redo_.clear();
  undoBytes_ = 0;
  return 0;
}

int64_t EditBuffer::edgeXfade() const {
  return std::max<int64_t>(1, std::llround(kEdgeXfadeSec * rate_));
}

int EditBuffer::peaks(int64_t from, int64_t to, float* out, int bins) const {
  if (!out || bins <= 0 || from < 0 || to > frames_ || from >= to) return -1;
  const int ch = channels();
  const int64_t span = to - from;
  for (int b = 0; b < bins; ++b) {
    int64_t s = from + span * b / bins;
    int64_t e = from + span * (b + 1) / bins;
    if (e <= s) e = s + 1;  // more bins than frames: the frame under the bin
    for (int c = 0; c < ch; ++c) {
      const float* d = data_[static_cast<size_t>(c)].data();
      float mn = d[s], mx = d[s];
      for (int64_t i = s + 1; i < e; ++i) {
        mn = std::min(mn, d[i]);
        mx = std::max(mx, d[i]);
      }
      out[(static_cast<size_t>(b) * ch + c) * 2] = mn;
      out[(static_cast<size_t>(b) * ch + c) * 2 + 1] = mx;
    }
  }
  return bins;
}

void EditBuffer::splice(int64_t at, size_t removeLen, const std::vector<std::vector<float>>& insert) {
  for (size_t c = 0; c < data_.size(); ++c) {
    auto& d = data_[c];
    const auto& ins = insert[c];
    const auto first = d.begin() + at;
    if (ins.size() == removeLen) {
      std::copy(ins.begin(), ins.end(), first);
    } else if (ins.size() < removeLen) {
      std::copy(ins.begin(), ins.end(), first);
      d.erase(first + static_cast<std::ptrdiff_t>(ins.size()), first + static_cast<std::ptrdiff_t>(removeLen));
    } else {
      std::copy(ins.begin(), ins.begin() + static_cast<std::ptrdiff_t>(removeLen), first);
      d.insert(first + static_cast<std::ptrdiff_t>(removeLen), ins.begin() + static_cast<std::ptrdiff_t>(removeLen),
               ins.end());
    }
  }
  frames_ = static_cast<int64_t>(data_[0].size());
}

void EditBuffer::push(Step s) {
  redo_.clear();
  undoBytes_ += s.bytes();
  undo_.push_back(std::move(s));
  while (undo_.size() > kMaxUndo || (undoBytes_ > kMaxUndoBytes && undo_.size() > 1)) {
    undoBytes_ -= undo_.front().bytes();
    undo_.pop_front();
  }
}

int EditBuffer::apply(int op, int64_t from, int64_t to, float param) {
  if (op < 0 || op >= kOpCount || data_.empty() || from < 0 || to > frames_ || from >= to) return -1;
  if (op == kGainDb && !(std::isfinite(param) && param >= -24.f && param <= 24.f)) return -1;
  if (op == kDelete && to - from >= frames_) return -1;  // nothing would be left
  const size_t ch = data_.size();
  const int64_t n = to - from;
  try {
    Step s;
    s.before.resize(ch);
    s.after.resize(ch);
    auto take = [&](int64_t a, int64_t b) {
      for (size_t c = 0; c < ch; ++c)
        s.before[c].assign(data_[c].begin() + a, data_[c].begin() + b);
    };
    switch (op) {
      case kNormalize: {
        take(from, to);
        float peak = 0.f;
        for (const auto& c : s.before)
          for (float v : c) peak = std::max(peak, std::fabs(v));
        const float g = peak > 0.f && std::isfinite(peak)
                            ? static_cast<float>(std::pow(10.0, kNormalizeCeilingDb / 20.0) / peak)
                            : 1.f;
        s.after = s.before;
        for (auto& c : s.after)
          for (float& v : c) v *= g;  // one gain for every channel
        s.at = from;
        break;
      }
      case kFadeIn:
      case kFadeOut: {
        take(from, to);
        s.after = s.before;
        for (int64_t i = 0; i < n; ++i) {
          const double t = n > 1 ? static_cast<double>(i) / static_cast<double>(n - 1) : 1.0;
          const float g = static_cast<float>(op == kFadeIn ? std::sin(t * kHalfPi) : std::cos(t * kHalfPi));
          for (auto& c : s.after) c[static_cast<size_t>(i)] *= g;
        }
        s.at = from;
        break;
      }
      case kReverse:
        take(from, to);
        s.after = s.before;
        for (auto& c : s.after) std::reverse(c.begin(), c.end());
        s.at = from;
        break;
      case kGainDb: {
        take(from, to);
        s.after = s.before;
        const float g = static_cast<float>(std::pow(10.0, static_cast<double>(param) / 20.0));
        for (auto& c : s.after)
          for (float& v : c) v *= g;
        s.at = from;
        break;
      }
      case kSilence: {
        take(from, to);
        const int64_t x = std::min(edgeXfade(), n / 2);
        for (size_t c = 0; c < ch; ++c) {
          auto& a = s.after[c];
          a.assign(static_cast<size_t>(n), 0.f);
          const auto& b = s.before[c];
          for (int64_t i = 0; i < x; ++i) {
            a[static_cast<size_t>(i)] = b[static_cast<size_t>(i)] * rampDown(i, x);
            const size_t j = static_cast<size_t>(n - 1 - i);
            a[j] = b[j] * rampDown(i, x);
          }
        }
        s.at = from;
        break;
      }
      case kDelete: {
        // The x frames before `from` cross-fade (equal power) into the last x
        // deleted frames, so the result is exactly n frames shorter and the
        // join continues into data_[to] without a step.
        const int64_t x = std::min({edgeXfade(), from, n});
        take(from - x, to);
        for (size_t c = 0; c < ch; ++c) {
          const auto& b = s.before[c];
          auto& a = s.after[c];
          a.resize(static_cast<size_t>(x));
          for (int64_t i = 0; i < x; ++i)
            a[static_cast<size_t>(i)] =
                b[static_cast<size_t>(i)] * rampDown(i, x) + b[static_cast<size_t>(n + i)] * rampUp(i, x);
        }
        s.at = from - x;
        break;
      }
      case kCrop: {
        take(0, frames_);
        const int64_t x = std::min(edgeXfade(), n / 2);
        for (size_t c = 0; c < ch; ++c) {
          auto& a = s.after[c];
          a.assign(s.before[c].begin() + from, s.before[c].begin() + to);
          for (int64_t i = 0; i < x; ++i) {
            if (from > 0) a[static_cast<size_t>(i)] *= rampUp(i, x);
            if (to < frames_) a[static_cast<size_t>(n - 1 - i)] *= rampUp(i, x);
          }
        }
        s.at = 0;
        break;
      }
      default: return -1;
    }
    splice(s.at, s.before[0].size(), s.after);
    push(std::move(s));
    return 0;
  } catch (const std::bad_alloc&) {
    return -3;
  } catch (const std::length_error&) {
    return -3;
  }
}

int EditBuffer::undo() {
  if (undo_.empty()) return -1;
  Step s = std::move(undo_.back());
  undo_.pop_back();
  undoBytes_ -= s.bytes();
  splice(s.at, s.after[0].size(), s.before);
  redo_.push_back(std::move(s));
  return 0;
}

int EditBuffer::redo() {
  if (redo_.empty()) return -1;
  Step s = std::move(redo_.back());
  redo_.pop_back();
  splice(s.at, s.before[0].size(), s.after);
  undoBytes_ += s.bytes();
  undo_.push_back(std::move(s));
  return 0;
}

std::shared_ptr<const AudioBuffer> EditBuffer::copyRange(int64_t from, int64_t to) const {
  auto b = std::make_shared<AudioBuffer>();
  b->channels = channels();
  b->frames = to - from;
  b->data.resize(data_.size());
  for (size_t c = 0; c < data_.size(); ++c) b->data[c].assign(data_[c].begin() + from, data_[c].begin() + to);
  return b;
}

int EditBuffer::save(const std::filesystem::path& path) const {
  if (data_.empty()) return -1;
  WavWriter w;
  if (!w.open(path, rate_, channels(), WavWriter::kFloat32)) return -1;
  const float* L = data_[0].data();
  const float* R = data_.size() > 1 ? data_[1].data() : L;
  constexpr int64_t kBlock = 65536;
  for (int64_t i = 0; i < frames_; i += kBlock) {
    const int n = static_cast<int>(std::min(kBlock, frames_ - i));
    if (!w.write(L + i, R + i, n)) {
      w.abort();
      return -1;
    }
  }
  return w.finish() ? 0 : -1;
}

}  // namespace musian
