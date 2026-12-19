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

void InputBus::release(int k, const Quiesce& q) {
  Stream& s = streams_[static_cast<size_t>(k)];
  if (--s.refs > 0) return;
  s.active.store(false, std::memory_order_seq_cst);
  q();  // the audio thread no longer reads this stream
  if (s.src) s.src->close();  // no capture callback after this
  s.src.reset();
  s.id.clear();
  s.rs[0].reset();
  s.rs[1].reset();
  s.rsRate = 0;
  while (s.ring.available() > 0) s.ring.get();  // consumer side is idle now
}

int InputBus::setInput(int insert, const std::string* id, int mode, const Quiesce& q) {
  if (!valid(insert) || mode < 0 || mode > 2) return -1;
  int k = -1;
  if (id) {
    for (int j = 0; j < kStreams; ++j)
      if (streams_[static_cast<size_t>(j)].refs > 0 && streams_[static_cast<size_t>(j)].id == *id) k = j;
    if (k < 0) {
      for (int j = 0; j < kStreams && k < 0; ++j)
        if (streams_[static_cast<size_t>(j)].refs == 0) k = j;
      if (k < 0) return CaptureBackend::kFailed;
      if (!backend_) return CaptureBackend::kMissing;
      Stream& s = streams_[static_cast<size_t>(k)];
      int err = CaptureBackend::kFailed;
      auto src = backend_->open(
          *id, [this, &s](const float* d, int f, int ch, int r) { onCapture(s, d, f, ch, r); }, &err);
      if (!src) return err;
      s.channels = src->channels();
      s.latency = src->sampleRate() > 0
                      ? static_cast<int>(std::llround(static_cast<double>(src->latencyFrames()) * rate_ / src->sampleRate()))
                      : 0;
      s.src = std::move(src);
      s.id = *id;
      s.active.store(true, std::memory_order_release);
      // refs counted below
    }
    if (mode == 1 && streams_[static_cast<size_t>(k)].channels < 2) {
      if (streams_[static_cast<size_t>(k)].refs == 0) {
        streams_[static_cast<size_t>(k)].refs = 1;
        release(k, q);
      }
      return -1;
    }
    ++streams_[static_cast<size_t>(k)].refs;
  }
  const int old = route_[insert].load(std::memory_order_relaxed);
  route_[insert].store(-1, std::memory_order_seq_cst);
  if (old >= 0) {
    q();
    release(old, q);
  }
  mode_[insert].store(mode, std::memory_order_release);
  if (k >= 0) route_[insert].store(k, std::memory_order_seq_cst);
  return 0;
}

int InputBus::setArmed(int insert, bool on) {
  if (!valid(insert)) return -1;
  armed_[insert].store(on, std::memory_order_release);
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

void InputBus::onCapture(Stream& s, const float* data, int frames, int ch, int rate) {
  if (frames <= 0 || ch <= 0 || rate <= 0) return;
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
    if (s.ring.freeSpace() < static_cast<size_t>(got) * 2) {
      if (countDrops_.load(std::memory_order_acquire)) drops_.fetch_add(got, std::memory_order_acq_rel);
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

void InputBus::pull(int n) {
  n = std::min(n, maxBlock_);
  for (auto& s : streams_) {
    if (!s.active.load(std::memory_order_acquire)) continue;
    const int m = static_cast<int>(std::min<size_t>(s.ring.available() / 2, static_cast<size_t>(n)));
    for (int i = 0; i < m; ++i) {
      s.L[static_cast<size_t>(i)] = s.ring.get();
      s.R[static_cast<size_t>(i)] = s.ring.get();
    }
    std::fill(s.L.begin() + m, s.L.begin() + n, 0.f);
    std::fill(s.R.begin() + m, s.R.begin() + n, 0.f);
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
