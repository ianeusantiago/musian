#include "engine.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "io/audio_file.h"

namespace musian {

namespace {
void atomicMax(std::atomic<float>& a, float v) {
  float cur = a.load(std::memory_order_relaxed);
  while (v > cur && !a.compare_exchange_weak(cur, v, std::memory_order_relaxed)) {
  }
}
}  // namespace

Engine::Engine(int sampleRate, DeviceFactory factory)
    : factory_(std::move(factory)), transport_(sampleRate), metronome_(sampleRate), scratchL_(kMaxBlock), scratchR_(kMaxBlock) {
  sampleRate_ = sampleRate;
  current_ = new TimelineSnapshot();
}

Engine::~Engine() {
  stopDevice();
  TimelineSnapshot* s = nullptr;
  while (publishQ_.pop(s)) delete s;
  while (retireQ_.pop(s)) delete s;
  delete pending_;
  delete waiting_;
  delete current_;
}

int Engine::startDevice() {
  std::lock_guard lk(mu_);
  flushLocked();
  if (device_) {
    if (device_->healthy()) return 0;
    device_->close();  // dead device (e.g. unplugged): drop it and reopen below
    device_.reset();
    deviceRunning_.store(false, std::memory_order_release);
  }
  auto dev = factory_ ? factory_() : nullptr;
  if (!dev) return -1;
  deviceRunning_.store(true, std::memory_order_release);  // before callbacks start
  if (!dev->open(sampleRate_, [this](float* out, int n) { render(out, n); })) {
    deviceRunning_.store(false, std::memory_order_release);
    return -2;
  }
  device_ = std::move(dev);
  return 0;
}

bool Engine::deviceHealthy() {
  std::lock_guard lk(mu_);
  return device_ && device_->healthy();
}

void Engine::stopDevice() {
  std::lock_guard lk(mu_);
  if (device_) {
    device_->close();  // no callbacks after close() returns
    device_.reset();
    deviceRunning_.store(false, std::memory_order_release);
  }
}

Track* Engine::findTrack(int id) {
  for (auto& t : model_.tracks)
    if (t.id == id) return &t;
  return nullptr;
}

Clip* Engine::findClip(int id, Track** owner) {
  for (auto& t : model_.tracks)
    for (auto& c : t.clips)
      if (c.id == id) {
        if (owner) *owner = &t;
        return &c;
      }
  return nullptr;
}

void Engine::flushLocked() {
  TimelineSnapshot* s = nullptr;
  while (retireQ_.pop(s)) delete s;
  if (pending_ && publishQ_.push(pending_)) pending_ = nullptr;
  while (!pendingCmds_.empty() && cmdQ_.push(pendingCmds_.front()))
    pendingCmds_.erase(pendingCmds_.begin());
}

void Engine::publishLocked() {
  // Latest wins: an unpublished pending snapshot is superseded.
  delete pending_;
  pending_ = new TimelineSnapshot(model_);
  if (publishQ_.push(pending_)) pending_ = nullptr;
}

void Engine::pushCommand(const Command& c) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (!pendingCmds_.empty() || !cmdQ_.push(c)) pendingCmds_.push_back(c);
}

int Engine::addTrack() {
  std::lock_guard lk(mu_);
  flushLocked();
  Track t;
  t.id = nextTrackId_++;
  model_.tracks.push_back(std::move(t));
  publishLocked();
  return model_.tracks.back().id;
}

int Engine::loadClip(int trackId, const std::string& path, int64_t start) {
  {
    std::lock_guard lk(mu_);
    flushLocked();
    if (!findTrack(trackId)) return kUnknownTrack;
  }
  if (start < 0) return -1;
  // Decode outside the lock (slow I/O).
  LoadResult r = loadAudioFile(path, sampleRate_);
  switch (r.error) {
    case LoadError::None: break;
    case LoadError::NotFound: return -1;
    case LoadError::Unsupported: return -2;
    case LoadError::Corrupt: return -3;
  }
  if (!r.buffer) return -3;
  std::lock_guard lk(mu_);
  flushLocked();
  Track* t = findTrack(trackId);
  if (!t) return kUnknownTrack;
  Clip c;
  c.id = nextClipId_++;
  c.buffer = r.buffer;
  c.start = start;
  c.length = r.buffer->frames;
  t->clips.push_back(c);
  publishLocked();
  return c.id;
}

int Engine::moveClip(int clipId, int trackId, int64_t start) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (start < 0) return -1;
  Track* owner = nullptr;
  Clip* c = findClip(clipId, &owner);
  if (!c) return -1;
  Track* dst = findTrack(trackId);
  if (!dst) return kUnknownTrack;
  if (dst == owner) {
    c->start = start;
  } else {
    Clip moved = *c;
    moved.start = start;
    owner->clips.erase(owner->clips.begin() + (c - owner->clips.data()));
    dst->clips.push_back(std::move(moved));
  }
  publishLocked();
  return 0;
}

int Engine::removeClip(int clipId) {
  std::lock_guard lk(mu_);
  flushLocked();
  Track* owner = nullptr;
  Clip* c = findClip(clipId, &owner);
  if (!c) return -1;
  owner->clips.erase(owner->clips.begin() + (c - owner->clips.data()));
  publishLocked();
  return 0;
}

int64_t Engine::clipLength(int clipId) {
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  return c ? c->length : -1;
}

int Engine::clipPeaks(int clipId, float* out, int bins) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (!out || bins <= 0) return -2;
  Clip* c = findClip(clipId);
  if (!c || !c->buffer) return -1;
  const AudioBuffer& b = *c->buffer;
  const float* L = b.data.empty() ? nullptr : b.data[0].data();
  const float* R = b.data.size() > 1 ? b.data[1].data() : L;
  const int64_t first = c->offset, len = c->length;
  for (int i = 0; i < bins; ++i) {
    const int64_t s = first + len * i / bins;
    int64_t e = first + len * (i + 1) / bins;
    e = std::min(e, b.frames);
    float mn = 0.f, mx = 0.f;
    bool any = false;
    for (int64_t f = s; f < e && L; ++f) {
      const float m = 0.5f * (L[f] + R[f]);
      if (!any) { mn = mx = m; any = true; }
      mn = std::min(mn, m);
      mx = std::max(mx, m);
    }
    out[i * 2] = mn;
    out[i * 2 + 1] = mx;
  }
  return bins;
}

#define MUSIAN_TRACK_SETTER(name, field, type)          \
  void Engine::name(int trackId, type v) {              \
    std::lock_guard lk(mu_);                            \
    flushLocked();                                      \
    if (Track* t = findTrack(trackId)) {                \
      t->field = v;                                     \
      publishLocked();                                  \
    }                                                   \
  }
MUSIAN_TRACK_SETTER(setTrackVolume, volume, float)
MUSIAN_TRACK_SETTER(setTrackPan, pan, float)
MUSIAN_TRACK_SETTER(setTrackMute, mute, bool)
MUSIAN_TRACK_SETTER(setTrackSolo, solo, bool)
#undef MUSIAN_TRACK_SETTER

void Engine::play() { pushCommand({CmdType::Play}); }
void Engine::stop() { pushCommand({CmdType::Stop}); }

int Engine::setBpm(double bpm) {
  if (!(bpm >= 10.0 && bpm <= 522.0)) return -1;  // Transport::setBpm rules
  Command c{CmdType::Bpm};
  c.bpm = bpm;
  pushCommand(c);
  return 0;
}

int Engine::setLoop(int64_t s, int64_t e, bool enabled) {
  if (s < 0 || e <= s) return -1;  // Transport::setLoop rules
  Command c{CmdType::Loop};
  c.s = s;
  c.e = e;
  c.enabled = enabled;
  pushCommand(c);
  return 0;
}

int Engine::seek(int64_t frame) {
  if (frame < 0) return -1;
  Command c{CmdType::Seek};
  c.s = frame;
  pushCommand(c);
  return 0;
}

void Engine::setMasterVolume(float v) {
  if (!std::isfinite(v)) return;
  masterVolume_.store(std::clamp(v, 0.0f, 1.0f), std::memory_order_release);
}

int Engine::setClipRegion(int clipId, int64_t offset, int64_t length) {
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  if (!c || !c->buffer) return -1;
  if (offset < 0 || length < 1 || offset > c->buffer->frames ||
      length > c->buffer->frames - offset)
    return -1;
  c->offset = offset;
  c->length = length;
  publishLocked();
  return 0;
}

int Engine::setClipGain(int clipId, float gain) {
  if (!(gain >= 0.0f && gain <= 4.0f)) return -1;  // also rejects NaN
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  if (!c) return -1;
  c->gain = gain;
  publishLocked();
  return 0;
}

int Engine::setClipMute(int clipId, bool muted) {
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  if (!c) return -1;
  c->mute = muted;
  publishLocked();
  return 0;
}

int Engine::duplicateClip(int clipId, int trackId, int64_t start) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (start < 0) return -1;
  Clip* src = findClip(clipId);
  if (!src) return -1;
  Track* dst = findTrack(trackId);
  if (!dst) return kUnknownTrack;
  Clip copy = *src;  // shares the decoded buffer (shared_ptr)
  copy.id = nextClipId_++;
  copy.start = start;
  dst->clips.push_back(std::move(copy));  // may invalidate src; not used after
  publishLocked();
  return dst->clips.back().id;
}

void Engine::masterPeak(float* l, float* r) {
  const float pl = peakL_.exchange(0.f);
  const float pr = peakR_.exchange(0.f);
  if (l) *l = pl;
  if (r) *r = pr;
}

void Engine::render(float* out, int frames) {
  if (!out || frames <= 0) return;
  while (frames > 0) {
    const int n = std::min(frames, kMaxBlock);
    renderBlock(out, n);
    out += static_cast<size_t>(n) * 2;
    frames -= n;
  }
}

void Engine::renderOffline(float* out, int frames) {
  if (deviceRunning()) {
    if (out && frames > 0) std::memset(out, 0, sizeof(float) * static_cast<size_t>(frames) * 2);
    return;
  }
  render(out, frames);
}

void Engine::renderBlock(float* out, int n) {
  Command cmd;
  while (cmdQ_.pop(cmd)) {
    switch (cmd.type) {
      case CmdType::Play: transport_.play(); break;
      case CmdType::Stop: transport_.stop(); break;
      case CmdType::Bpm: transport_.setBpm(cmd.bpm); break;
      case CmdType::Loop: transport_.setLoop(cmd.s, cmd.e, cmd.enabled); break;
      case CmdType::Seek: transport_.setPosition(cmd.s); break;
    }
  }
  // Swap only once the old snapshot is retired; if retireQ_ is full, keep the
  // popped snapshot in waiting_ and retry next block (no leak, no free here).
  for (;;) {
    if (!waiting_ && !publishQ_.pop(waiting_)) break;
    if (!retireQ_.push(current_)) break;
    current_ = waiting_;
    waiting_ = nullptr;
  }

  std::memset(out, 0, sizeof(float) * static_cast<size_t>(n) * 2);
  Transport::Segment segs[2] = {};
  const int count = transport_.advance(n, segs);
  float pl = 0.f, pr = 0.f;
  const float master = masterVolume_.load(std::memory_order_acquire);
  const bool click = metronome_on_.load(std::memory_order_acquire);
  const double fpb = transport_.framesPerBeat();
  for (int i = 0; i < count; ++i) {
    const auto& sg = segs[i];
    renderTimeline(*current_, sg.timelineFrame, sg.length, scratchL_.data(), scratchR_.data());
    if (click) metronome_.render(sg.timelineFrame, sg.length, fpb, scratchL_.data(), scratchR_.data());
    for (int f = 0; f < sg.length; ++f) {
      scratchL_[f] *= master;
      scratchR_[f] *= master;
    }
    float* o = out + static_cast<size_t>(sg.bufferOffset) * 2;
    for (int f = 0; f < sg.length; ++f) {
      o[f * 2] = scratchL_[f];
      o[f * 2 + 1] = scratchR_[f];
      pl = std::max(pl, std::fabs(scratchL_[f]));
      pr = std::max(pr, std::fabs(scratchR_[f]));
    }
  }
  atomicMax(peakL_, pl);
  atomicMax(peakR_, pr);
  position_.store(transport_.position(), std::memory_order_release);
}

}  // namespace musian
