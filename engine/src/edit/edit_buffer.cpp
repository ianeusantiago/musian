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
  for (const auto& c : seg) n += c.size() * sizeof(float);
  return n;
}

int EditBuffer::open(const std::string& pathUtf8) {
  LoadResult r = loadAudioFileNative(pathUtf8, kMaxSeconds);
  if (r.error == LoadError::TooLong) return -2;
  if (r.error != LoadError::None || !r.buffer || r.sourceRate <= 0) return -1;
  rate_ = r.sourceRate;
  frames_ = r.buffer->frames;
  // The loader's buffer is ours alone: take its planes (no copy).
  auto b = std::make_shared<AudioBuffer>();
  b->channels = r.buffer->channels;
  b->frames = r.buffer->frames;
  b->data = std::move(const_cast<AudioBuffer&>(*r.buffer).data);
  r.buffer.reset();
  buf_ = std::move(b);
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
      const float* d = buf_->data[static_cast<size_t>(c)].data();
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

void EditBuffer::checkpoint() const {
  if (failAt_ > 0 && --failAt_ == 0) throw std::bad_alloc();
}

void EditBuffer::exchange(Step& st) {
  const size_t ch = buf_->data.size();
  const size_t at = static_cast<size_t>(st.at);
  if (at == 0 && st.len == buf_->data[0].size()) {  // the whole buffer: swap, no copy
    buf_->data.swap(st.seg);
  } else if (st.seg[0].size() == st.len) {     // same length: swap in place
    for (size_t c = 0; c < ch; ++c)
      std::swap_ranges(st.seg[c].begin(), st.seg[c].end(), buf_->data[c].begin() + static_cast<std::ptrdiff_t>(at));
  } else {  // length changes: build everything first (may throw), then swap
    checkpoint();
    Planes next(ch), out(ch);
    for (size_t c = 0; c < ch; ++c) {
      checkpoint();
      const auto& d = buf_->data[c];
      const auto first = d.begin() + static_cast<std::ptrdiff_t>(at);
      const auto last = first + static_cast<std::ptrdiff_t>(st.len);
      out[c].assign(first, last);
      auto& o = next[c];
      o.reserve(d.size() - st.len + st.seg[c].size());
      o.insert(o.end(), d.begin(), first);
      o.insert(o.end(), st.seg[c].begin(), st.seg[c].end());
      o.insert(o.end(), last, d.end());
    }
    buf_->data.swap(next);
    st.seg.swap(out);
  }
  frames_ = static_cast<int64_t>(buf_->data[0].size());
  buf_->frames = frames_;
}

void EditBuffer::trimUndo() noexcept {
  while (undo_.size() > kMaxUndo || (undoBytes_ > maxUndoBytes_ && !undo_.empty())) {
    undoBytes_ -= undo_.front().bytes();
    undo_.pop_front();
  }
}

// Exchanges `st` with the buffer and moves it onto `dst`. Strong guarantee:
// the slot on dst is made first; on a throw nothing has changed.
void EditBuffer::exchangeInto(Step&& st, std::deque<Step>& dst) {
  unshare();
  checkpoint();
  dst.emplace_back();
  try {
    const size_t newLen = st.seg[0].size();
    exchange(st);
    st.len = newLen;
  } catch (...) {
    dst.pop_back();
    throw;
  }
  dst.back() = std::move(st);
}

int EditBuffer::apply(int op, int64_t from, int64_t to, float param) {
  if (op < 0 || op >= kOpCount || !buf_ || buf_->data.empty() || from < 0 || to > frames_ || from >= to) return -1;
  if (op == kGainDb && !(std::isfinite(param) && param >= -24.f && param <= 24.f)) return -1;
  if (op == kDelete && to - from >= frames_) return -1;  // nothing would be left
  const size_t ch = buf_->data.size();
  const int64_t n = to - from;
  try {
    checkpoint();
    Step s;  // seg = the new content of [at, at + len)
    s.seg.resize(ch);
    auto seg = [&](size_t c) -> std::vector<float>& { return s.seg[c]; };
    auto src = [&](size_t c) { return buf_->data[c].data(); };
    auto scaleRange = [&](float g) {
      for (size_t c = 0; c < ch; ++c) {
        seg(c).resize(static_cast<size_t>(n));
        const float* in = src(c) + from;
        float* o = seg(c).data();
        for (int64_t i = 0; i < n; ++i) o[i] = in[i] * g;
      }
    };
    s.at = from;
    s.len = static_cast<size_t>(n);
    switch (op) {
      case kNormalize: {
        float peak = 0.f;
        for (size_t c = 0; c < ch; ++c) {
          const float* d = src(c);
          for (int64_t i = from; i < to; ++i) {  // plain compares: fast in unoptimised builds too
            const float a = d[i] < 0.f ? -d[i] : d[i];
            if (a > peak) peak = a;
          }
        }
        const float g = peak > 0.f && std::isfinite(peak)
                            ? static_cast<float>(std::pow(10.0, kNormalizeCeilingDb / 20.0) / peak)
                            : 1.f;
        scaleRange(g);  // one gain for every channel
        break;
      }
      case kGainDb:
        scaleRange(static_cast<float>(std::pow(10.0, static_cast<double>(param) / 20.0)));
        break;
      case kFadeIn:
      case kFadeOut:
        for (size_t c = 0; c < ch; ++c) {
          seg(c).resize(static_cast<size_t>(n));
          const float* in = src(c) + from;
          for (int64_t i = 0; i < n; ++i) {
            const double t = n > 1 ? static_cast<double>(i) / static_cast<double>(n - 1) : 1.0;
            const float g = static_cast<float>(op == kFadeIn ? std::sin(t * kHalfPi) : std::cos(t * kHalfPi));
            seg(c)[static_cast<size_t>(i)] = in[i] * g;
          }
        }
        break;
      case kReverse:
        for (size_t c = 0; c < ch; ++c) seg(c).assign(buf_->data[c].rbegin() + (frames_ - to), buf_->data[c].rbegin() + (frames_ - from));
        break;
      case kSilence: {
        const int64_t x = std::min(edgeXfade(), n / 2);
        for (size_t c = 0; c < ch; ++c) {
          auto& a = seg(c);
          a.assign(static_cast<size_t>(n), 0.f);
          const float* in = src(c) + from;
          for (int64_t i = 0; i < x; ++i) {
            a[static_cast<size_t>(i)] = in[i] * rampDown(i, x);
            const int64_t j = n - 1 - i;
            a[static_cast<size_t>(j)] = in[j] * rampDown(i, x);
          }
        }
        break;
      }
      case kDelete: {
        // The x frames before `from` cross-fade (equal power) into the last x
        // deleted frames, so the result is exactly n frames shorter and the
        // join continues into buf_->data[to] without a step.
        const int64_t x = std::min({edgeXfade(), from, n});
        for (size_t c = 0; c < ch; ++c) {
          const float* d = src(c);
          auto& a = seg(c);
          a.resize(static_cast<size_t>(x));
          for (int64_t i = 0; i < x; ++i)
            a[static_cast<size_t>(i)] = d[from - x + i] * rampDown(i, x) + d[to - x + i] * rampUp(i, x);
        }
        s.at = from - x;
        s.len = static_cast<size_t>(to - (from - x));
        break;
      }
      case kCrop: {
        const int64_t x = std::min(edgeXfade(), n / 2);
        for (size_t c = 0; c < ch; ++c) {
          auto& a = seg(c);
          a.assign(buf_->data[c].begin() + from, buf_->data[c].begin() + to);
          for (int64_t i = 0; i < x; ++i) {
            if (from > 0) a[static_cast<size_t>(i)] *= rampUp(i, x);
            if (to < frames_) a[static_cast<size_t>(n - 1 - i)] *= rampUp(i, x);
          }
        }
        s.at = 0;
        s.len = static_cast<size_t>(frames_);
        break;
      }
      default: return -1;
    }
    exchangeInto(std::move(s), undo_);  // seg now holds the old content
    redo_.clear();
    undoBytes_ += undo_.back().bytes();
    trimUndo();
    return 0;
  } catch (const std::bad_alloc&) {
    return -4;
  } catch (const std::length_error&) {
    return -4;
  }
}

int EditBuffer::undo() {
  if (undo_.empty()) return -1;
  try {
    Step& st = undo_.back();
    const size_t bytes = st.bytes();
    exchangeInto(std::move(st), redo_);
    undo_.pop_back();
    undoBytes_ -= bytes;
    return 0;
  } catch (const std::bad_alloc&) {
    return -4;
  } catch (const std::length_error&) {
    return -4;
  }
}

int EditBuffer::redo() {
  if (redo_.empty()) return -1;
  try {
    exchangeInto(std::move(redo_.back()), undo_);
    redo_.pop_back();
    undoBytes_ += undo_.back().bytes();
    trimUndo();
    return 0;
  } catch (const std::bad_alloc&) {
    return -4;
  } catch (const std::length_error&) {
    return -4;
  }
}

void EditBuffer::unshare() {
  if (buf_.use_count() <= 1) return;
  checkpoint();
  auto b = std::make_shared<AudioBuffer>(*buf_);  // may throw: nothing changed yet
  buf_ = std::move(b);
}

int EditBuffer::save(const std::filesystem::path& path) const {
  if (!buf_ || buf_->data.empty()) return -1;
  WavWriter w;
  if (!w.open(path, rate_, channels(), WavWriter::kFloat32)) return -1;
  const float* L = buf_->data[0].data();
  const float* R = buf_->data.size() > 1 ? buf_->data[1].data() : L;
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
