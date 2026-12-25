#include "core/input_bus.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "CDSPResampler.h"

namespace musian {

FloatRing::FloatRing(size_t capacityPow2) : buf_(capacityPow2, 0.f), mask_(capacityPow2 - 1) {}

void InputBus::RsDelete::operator()(r8b::CDSPResampler24* p) const { delete p; }

namespace {
constexpr int kRsMaxIn = 4096;
}

InputBus::InputBus(int engineRate, int maxBlock)
    : rate_(engineRate), maxBlock_(maxBlock), scratch_(static_cast<size_t>(maxBlock) * 2) {
  for (auto& s : streams_) {
    s.L.assign(static_cast<size_t>(maxBlock), 0.f);
    s.R.assign(static_cast<size_t>(maxBlock), 0.f);
  }
  for (int i = 0; i < kInserts; ++i) {
    route_[i].store(-1);
    monitor_[i].store(true);  // FL: monitor while armed
  }
}

InputBus::~InputBus() {
  for (auto& s : streams_) {
    s.active.store(false);
    if (s.src) s.src->close();
  }
}

void InputBus::setBackend(std::unique_ptr<CaptureBackend> b, const Quiesce& q) {
  for (int i = 1; i < kInserts; ++i) setInput(i, nullptr, 0, q);
  backend_ = std::move(b);
}

std::vector<InputDeviceInfo> InputBus::devices() { return backend_ ? backend_->devices() : std::vector<InputDeviceInfo>{}; }

void InputBus::closeStream(Stream& s, const Quiesce& q) {
  s.active.store(false, std::memory_order_seq_cst);
  q();  // the audio thread no longer reads this stream
  if (s.src) s.src->close();  // no capture callback after this
  s.src.reset();
  s.rs[0].reset();
  s.rs[1].reset();
  s.rsRate = 0;
  while (s.ring.available() > 0) s.ring.get();  // consumer side is idle now
  s.primed = false;
  s.blockPeak = 0;
  s.lastChunk.store(0);
}

void InputBus::release(int k, const Quiesce& q) {
  Stream& s = streams_[static_cast<size_t>(k)];
  if (--s.refs > 0) return;
  closeStream(s, q);
  s.id.clear();
}

int InputBus::openStream(Stream& s, const std::string& id) {
  if (!backend_) return CaptureBackend::kMissing;
  int err = CaptureBackend::kFailed;
  auto src = backend_->open(
      id, [this, &s](const float* d, int f, int ch, int r, bool g) { onCapture(s, d, f, ch, r, g); }, &err);
  if (!src) return err;
  s.channels = src->channels();
  const int sr = src->sampleRate();
  double lat = sr > 0 ? static_cast<double>(src->latencyFrames()) * rate_ / sr : 0.0;
  if (sr > 0 && sr != rate_) {  // samples held inside the resampler (real time)
    r8b::CDSPResampler24 probe(sr, rate_, kRsMaxIn);
    lat += static_cast<double>(probe.getInLenBeforeOutStart()) * rate_ / sr;
  }
  s.latency = static_cast<int>(std::llround(lat));
  s.src = std::move(src);
  s.id = id;
  s.newBlock.store(-1, std::memory_order_relaxed);  // of an output opened before: the first pull() tells
  s.active.store(true, std::memory_order_release);
  return 0;
}

int InputBus::setInput(int insert, const std::string* id, int mode, const Quiesce& q) {
  if (!valid(insert) || mode < 0 || mode > 2) return -1;
  int k = -1;
  if (id) {
    for (int j = 0; j < kStreams; ++j)
      if (streams_[static_cast<size_t>(j)].refs > 0 && streams_[static_cast<size_t>(j)].id == *id) k = j;
    if (k >= 0) {
      Stream& s = streams_[static_cast<size_t>(k)];
      if (!s.src || !s.src->healthy()) {  // lost (unplugged): reopen in place for every insert using it
        closeStream(s, q);
        const int r = openStream(s, *id);
        if (r != 0) return r;
      }
    } else {
      for (int j = 0; j < kStreams && k < 0; ++j)
        if (streams_[static_cast<size_t>(j)].refs == 0) k = j;
      if (k < 0) return CaptureBackend::kFailed;
      const int r = openStream(streams_[static_cast<size_t>(k)], *id);
      if (r != 0) return r;
    }
    Stream& s = streams_[static_cast<size_t>(k)];
    if (mode == 1 && s.channels < 2) {
      if (s.refs == 0) {
        s.refs = 1;
        release(k, q);
      }
      return -1;
    }
    ++s.refs;
  }
  const int old = route_[insert].load(std::memory_order_relaxed);
  route_[insert].store(-1, std::memory_order_seq_cst);
  if (old >= 0) {
    q();
    release(old, q);
  }
  mode_[insert].store(mode, std::memory_order_release);
  if (k >= 0) route_[insert].store(k, std::memory_order_seq_cst);
  refreshArmedUse();
  return 0;
}

void InputBus::refreshArmedUse() {
  for (int j = 0; j < kStreams; ++j) {
    bool any = false;
    for (int i = 1; i < kInserts; ++i)
      any = any || (route_[i].load(std::memory_order_acquire) == j && armed_[i].load(std::memory_order_acquire));
    streams_[static_cast<size_t>(j)].armedUse.store(any, std::memory_order_release);
  }
}

bool InputBus::healthy(int insert) const {
  if (!hasInput(insert)) return false;
  const Stream& s = streams_[static_cast<size_t>(route_[insert].load())];
  return s.active.load() && s.src && s.src->healthy();
}

int InputBus::setArmed(int insert, bool on) {
  if (!valid(insert)) return -1;
  armed_[insert].store(on, std::memory_order_release);
  refreshArmedUse();
  return 0;
}

int InputBus::setMonitor(int insert, bool on) {
  if (!valid(insert)) return -1;
  monitor_[insert].store(on, std::memory_order_release);
  return 0;
}

int InputBus::recordChannels(int insert) const {
  if (!hasInput(insert)) return 0;
  const Stream& s = streams_[static_cast<size_t>(route_[insert].load())];
  return mode_[insert].load() == 2 && s.channels >= 2 ? 2 : 1;
}

int InputBus::latencyFrames(int insert) const {
  if (!hasInput(insert)) return 0;
  return streams_[static_cast<size_t>(route_[insert].load())].latency;
}

void InputBus::onCapture(Stream& s, const float* data, int frames, int ch, int rate, bool glitch) {
  if (frames <= 0 || ch <= 0 || rate <= 0) return;
  if (glitch) countDrop(s, frames);  // the device lost data before this packet
  const bool resample = rate != rate_;
  if (resample && (s.rsRate != rate || !s.rs[0])) {
    for (auto& r : s.rs) r.reset(new r8b::CDSPResampler24(rate, rate_, kRsMaxIn));
    s.rsRate = rate;
  }
  int done = 0;
  while (done < frames) {
    const int m = std::min(frames - done, kRsMaxIn);
    for (int c = 0; c < 2; ++c) {
      auto& in = s.in[c];
      in.resize(static_cast<size_t>(m));
      const int src = std::min(c, ch - 1);  // mono: channel 2 mirrors channel 1
      for (int i = 0; i < m; ++i) in[static_cast<size_t>(i)] = data[static_cast<size_t>((done + i) * ch + src)];
    }
    const double* o[2] = {s.in[0].data(), s.in[1].data()};
    int got = m;
    if (resample) {
      double* op[2] = {nullptr, nullptr};
      got = s.rs[0]->process(s.in[0].data(), m, op[0]);
      s.rs[1]->process(s.in[1].data(), m, op[1]);
      o[0] = op[0];
      o[1] = op[1];
    }
    done += m;
    if (got <= 0) continue;
    s.lastChunk.store(got, std::memory_order_release);
    if (s.ring.freeSpace() < static_cast<size_t>(got) * 2) {
      countDrop(s, got);
      continue;
    }
    for (int i = 0; i < got; ++i) {
      s.ring.put(static_cast<float>(o[0][i]));
      s.ring.put(static_cast<float>(o[1][i]));
    }
    s.ring.publish();
  }
}

size_t InputBus::available(int insert) const {
  if (!valid(insert)) return 0;
  const int k = route_[insert].load(std::memory_order_acquire);
  if (k < 0) return 0;
  const Stream& s = streams_[static_cast<size_t>(k)];
  return s.active.load(std::memory_order_acquire) ? s.ring.available() / 2 : 0;
}

int InputBus::targetOf(const Stream& s, int n) const {
  // One render block + one capture packet (capped at 20 ms) + 2 ms margin.
  const int chunk = std::min(s.lastChunk.load(std::memory_order_acquire), rate_ / 50);
  return std::max(s.blockPeak, n) + chunk + rate_ / 500;
}

size_t InputBus::startFill(int insert) const {
  if (!valid(insert)) return 0;
  const int k = route_[insert].load(std::memory_order_acquire);
  if (k < 0) return 0;
  const Stream& s = streams_[static_cast<size_t>(k)];
  if (!s.active.load(std::memory_order_acquire)) return 0;
  return std::min(s.ring.available() / 2, static_cast<size_t>(targetOf(s, 0)));
}

size_t InputBus::lastFill(int insert) const {
  const int k = valid(insert) ? route_[insert].load() : -1;
  return k < 0 ? 0 : streams_[static_cast<size_t>(k)].lastFill.load();
}

int InputBus::targetFill(int insert) const {
  const int k = valid(insert) ? route_[insert].load() : -1;
  return k < 0 ? 0 : streams_[static_cast<size_t>(k)].target.load();
}

namespace {
inline float hermite(const float* x, float t) {
  const float c1 = 0.5f * (x[2] - x[0]);
  const float c2 = x[0] - 2.5f * x[1] + 2.f * x[2] - 0.5f * x[3];
  const float c3 = 0.5f * (x[3] - x[0]) + 1.5f * (x[1] - x[2]);
  return ((c3 * t + c2) * t + c1) * t + x[1];
}
constexpr double kMaxCorr = 1e-3;  // +-0.1 % rate correction
constexpr double kKp = 1e-5;       // per frame of fill error
constexpr double kKi = 1e-8;       // per frame of fill error, per block
}  // namespace

void InputBus::pull(int n) {
  n = std::min(n, maxBlock_);
  for (auto& s : streams_) {
    if (!s.active.load(std::memory_order_acquire)) continue;
    auto silence = [&] {
      std::fill(s.L.begin(), s.L.begin() + n, 0.f);
      std::fill(s.R.begin(), s.R.begin() + n, 0.f);
    };
    const bool resync = s.resync.exchange(false, std::memory_order_acq_rel);
    if (const int b = s.newBlock.exchange(-1, std::memory_order_acq_rel); b >= 0) s.blockPeak = b;
    const int target = targetOf(s, n);
    s.blockPeak = std::max(s.blockPeak, n);
    s.target.store(target, std::memory_order_relaxed);
    size_t avail = s.ring.available() / 2;
    const size_t high = static_cast<size_t>(2 * target + rate_ / 50);
    // Stale backlog: keep only the newest `target` frames. A flush asked for
    // (resync) or done while priming is intentional; past the high-water
    // mark while running it is lost audio and counts.
    // A (re-)prime trims to the target so the latency is the same as before
    // an underrun (the take stays aligned); only a requested flush is free.
    const bool flush = resync || !s.primed;
    if (avail > high || (flush && avail > static_cast<size_t>(target))) {
      const size_t drop = avail - static_cast<size_t>(target);
      for (size_t i = 0; i < drop * 2; ++i) s.ring.get();
      // Past high-water while running: lost audio, counted. A prime trim is not:
      // its timeline slots are the counted silent blocks of the re-prime.
      if (!flush) countDrop(s, static_cast<int64_t>(drop));
      avail = static_cast<size_t>(target);
    }
    s.lastFill.store(avail, std::memory_order_relaxed);
    if (!s.primed) {
      if (avail < static_cast<size_t>(target) || avail < 4) {
        silence();
        // While recording, every silent block stands in for input the take
        // never got (it stays aligned to the timeline): count it.
        countDrop(s, n);
        continue;
      }
      for (int j = 1; j < 4; ++j) {
        s.h[0][j] = s.ring.get();
        s.h[1][j] = s.ring.get();
      }
      s.h[0][0] = s.h[0][1];
      s.h[1][0] = s.h[1][1];
      avail -= 3;
      s.frac = 0;
      s.ef = 0;
      s.integ = 0;
      s.primed = true;
    }
    // PI on the smoothed fill error steers the read rate.
    const double e = static_cast<double>(avail) - target;
    s.ef += 0.05 * (e - s.ef);
    s.integ = std::clamp(s.integ + kKi * s.ef, -kMaxCorr, kMaxCorr);
    s.step = 1.0 + std::clamp(kKp * s.ef + s.integ, -kMaxCorr, kMaxCorr);
    // Output while input lasts; an underrun plays what is left, then silence
    // (counted) and re-primes. The re-prime rebuilds the cushion with
    // counted silence, so the take stays aligned to the timeline.
    int i = 0;
    bool dry = false;
    for (; i < n; ++i) {
      const float t = static_cast<float>(s.frac);
      s.L[static_cast<size_t>(i)] = hermite(s.h[0], t);
      s.R[static_cast<size_t>(i)] = hermite(s.h[1], t);
      s.frac += s.step;
      while (s.frac >= 1.0) {
        if (s.ring.available() < 2) {
          dry = true;
          break;
        }
        s.frac -= 1.0;
        for (int c = 0; c < 2; ++c) {
          s.h[c][0] = s.h[c][1];
          s.h[c][1] = s.h[c][2];
          s.h[c][2] = s.h[c][3];
        }
        s.h[0][3] = s.ring.get();
        s.h[1][3] = s.ring.get();
      }
      if (dry) {
        ++i;
        break;
      }
    }
    if (dry) {
      std::fill(s.L.begin() + i, s.L.begin() + n, 0.f);
      std::fill(s.R.begin() + i, s.R.begin() + n, 0.f);
      countDrop(s, n - i);
      s.primed = false;
    }
  }
}

bool InputBus::signal(int insert, const float** L, const float** R) const {
  if (!valid(insert)) return false;
  const int k = route_[insert].load(std::memory_order_acquire);
  if (k < 0) return false;
  const Stream& s = streams_[static_cast<size_t>(k)];
  if (!s.active.load(std::memory_order_acquire)) return false;
  const int mode = mode_[insert].load(std::memory_order_acquire);
  if (mode == 0) *L = *R = s.L.data();
  else if (mode == 1) *L = *R = s.R.data();
  else {
    *L = s.L.data();
    *R = s.channels >= 2 ? s.R.data() : s.L.data();
  }
  return true;
}

bool InputBus::failed(int insert) const {
  if (!valid(insert)) return false;
  const int k = route_[insert].load(std::memory_order_acquire);
  if (k < 0) return false;
  const Stream& s = streams_[static_cast<size_t>(k)];
  return s.active.load(std::memory_order_acquire) && s.src && !s.src->healthy();
}

}  // namespace musian
