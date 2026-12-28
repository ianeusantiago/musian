#include "engine.h"
#include "fx/effect.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <limits>
#include <thread>

#include "core/sequencer.h"
#include "io/audio_file.h"
#include "instruments/drum_pads.h"
#include "instruments/instrument.h"
#include "synth/synth_params.h"

namespace musian {

namespace {
void atomicMax(std::atomic<float>& a, float v) {
  float cur = a.load(std::memory_order_relaxed);
  while (v > cur && !a.compare_exchange_weak(cur, v, std::memory_order_relaxed)) {
  }
}
}  // namespace

Engine::Engine(int sampleRate, DeviceFactory factory)
    : factory_(std::move(factory)), sampler_(sampleRate), noteFx_(std::make_unique<NoteFx[]>(kNoteFxSlots)), fxDue_(std::make_unique<FxNote[]>(NoteFx::kRing)), seqEvents_(std::make_unique<SeqEvent[]>(kMaxSeqEvents)), transport_(sampleRate), metronome_(sampleRate), mixer_(sampleRate), load_(sampleRate), scratchL_(kMaxBlock), scratchR_(kMaxBlock), exportOut_(static_cast<size_t>(kMaxBlock) * 2),
      exportIns_(static_cast<size_t>(Mixer::kInserts - 1) * 2 * kMaxBlock),
      inputs_(sampleRate, kMaxBlock),
      filePreview_(sampleRate),
      stretch_(sampleRate, [this] { onStretchReady(); }) {
  sampleRate_ = sampleRate;
  mixer_.setLoadMeter(&load_);
  sampler_.setLoadMeter(&load_);
  inputs_.setBackend(createCaptureBackend(), [] {});
  live_ = std::make_unique<LiveNotes>(sampleRate);
  liveNow_ = [] {
    return static_cast<int64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
                                    std::chrono::steady_clock::now().time_since_epoch())
                                    .count());
  };
  midiBackend_ = createMidiInBackend();
  current_ = new TimelineSnapshot();
  pattern_.patterns.push_back(std::make_shared<const Pattern>());  // Pattern 1
  patCurrent_ = new PatternSnapshot(pattern_);
}

Engine::~Engine() {
  if (midiScanner_.joinable()) midiScanner_.join();
  setMidiBackend(nullptr);
  {
    std::lock_guard lk(exportMu_);
    export_.reset();  // cancels and joins the worker (it renders through this object)
  }
  stretch_.shutdown();  // no more onStretchReady() calls
  stopDevice();
  filePreview_.shutdown();
  {
    std::lock_guard lk(recMu_);
    recLive_.store(nullptr);
    recorder_.reset();  // ends the take and joins its writer
  }
  TimelineSnapshot* s = nullptr;
  while (publishQ_.pop(s)) delete s;
  while (retireQ_.pop(s)) delete s;
  delete pending_;
  delete waiting_;
  delete current_;
  PatternSnapshot* p = nullptr;
  while (patPublishQ_.pop(p)) delete p;
  while (patRetireQ_.pop(p)) delete p;
  delete patPending_;
  delete patWaiting_;
  delete patPrev_;
  delete patCurrent_;
  PreviewVoice* v = nullptr;
  while (prevPublishQ_.pop(v)) delete v;
  while (prevRetireQ_.pop(v)) delete v;
  delete prevPending_;
  delete prevWaiting_;
  delete prevCur_;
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
  stretch_.collect();
  TimelineSnapshot* s = nullptr;
  while (retireQ_.pop(s)) delete s;
  if (pending_ && publishQ_.push(pending_)) pending_ = nullptr;
  PatternSnapshot* p = nullptr;
  while (patRetireQ_.pop(p)) delete p;
  if (patPending_ && patPublishQ_.push(patPending_)) patPending_ = nullptr;
  for (auto& c : pattern_.channels)
    if (c.instrument) c.instrument->flushParams();
  while (!pendingCmds_.empty() && cmdQ_.push(pendingCmds_.front()))
    pendingCmds_.erase(pendingCmds_.begin());
}

void Engine::publishLocked() {
  syncStretchUseLocked();
  // Latest wins: an unpublished pending snapshot is superseded.
  delete pending_;
  pending_ = new TimelineSnapshot(model_);
  // Edits of anything else leave the revision: nothing is looked up again.
  uint64_t h = 14695981039346656037ull;
  const auto mix = [&h](uint64_t x) { h = (h ^ x) * 1099511628211ull; };
  for (const Track& t : pending_->tracks) {
    if (t.mute) continue;
    for (const Clip& c : t.clips) {
      if (c.automation <= 0 || c.mute) continue;
      for (const int64_t x : {static_cast<int64_t>(c.automation), c.start, c.length, c.offset}) mix(static_cast<uint64_t>(x));
      const auto it = std::lower_bound(pending_->automations.begin(), pending_->automations.end(), c.automation,
                                       [](const auto& p, int id) { return p->id < id; });
      if (it != pending_->automations.end()) mix(reinterpret_cast<uintptr_t>(it->get()));
    }
  }
  if (h != autoHash_) ++autoRevMade_;
  autoHash_ = h;
  pending_->autoRev = autoRevMade_;
  int slots = 0;
  for (const auto& a : pending_->automations) slots = std::max(slots, a->slot + 1);
  pending_->autoEnds.resize(static_cast<size_t>(slots));
  if (publishQ_.push(pending_)) pending_ = nullptr;
}

void Engine::publishPatternLocked() {
  syncStretchUseLocked();
  delete patPending_;
  patPending_ = new PatternSnapshot(pattern_);
  // Soloed (unmuted) layers solo their children, transitively.
  auto& chans = patPending_->channels;
  for (bool changed = true; changed;) {
    changed = false;
    for (const Channel& l : chans) {
      if (l.kind != Channel::kLayer || l.mute || !(l.solo || l.soloEff)) continue;
      for (int id : l.layerChildren)
        for (Channel& c : chans)
          if (c.id == id && !c.soloEff) changed = c.soloEff = true;
    }
  }
  if (patPublishQ_.push(patPending_)) patPending_ = nullptr;
}

Channel* Engine::findChannel(int id) {
  for (auto& c : pattern_.channels)
    if (c.id == id) return &c;
  return nullptr;
}

Pattern* Engine::editPattern(int id) {
  for (auto& slot : pattern_.patterns)
    if (slot->id == id) {
      auto copy = std::make_shared<Pattern>(*slot);  // the published one stays untouched
      Pattern* raw = copy.get();
      slot = std::move(copy);
      return raw;
    }
  return nullptr;
}

PatternChannel* Engine::patternData(Pattern& p, int ch) {
  for (auto& d : p.channels)
    if (d.channel == ch) return &d;
  p.channels.emplace_back();
  p.channels.back().channel = ch;
  return &p.channels.back();
}

int Engine::createPattern() {
  std::lock_guard lk(mu_);
  flushLocked();
  if (pattern_.patterns.size() >= static_cast<size_t>(Pattern::kMax)) return -1;
  auto p = std::make_shared<Pattern>();
  p->id = nextPatternId_++;  // channel data is created on first edit
  pattern_.patterns.push_back(p);
  publishPatternLocked();
  return p->id;
}

int Engine::deletePattern(int id) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (!findPattern(id) || pattern_.patterns.size() <= 1) return -1;
  std::erase_if(pattern_.patterns, [id](const auto& q) { return q->id == id; });
  if (pattern_.current == id) {
    int lowest = pattern_.patterns.front()->id;
    for (const auto& q : pattern_.patterns) lowest = std::min(lowest, q->id);
    pattern_.current = lowest;
  }
  bool clips = false;
  for (auto& t : model_.tracks) {
    const auto before = t.clips.size();
    std::erase_if(t.clips, [id](const Clip& c) { return c.pattern == id; });
    clips |= t.clips.size() != before;
  }
  if (clips) publishLocked();
  publishPatternLocked();
  return 0;
}

int Engine::selectPattern(int id) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (!findPattern(id)) return -1;
  pattern_.current = id;
  publishPatternLocked();
  return 0;
}

int Engine::setPatternLengthOf(int id, int steps) {
  if (steps < 1 || steps > Channel::kMaxSteps) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Pattern* p = editPattern(id);
  if (!p) return -1;
  p->length = steps;
  publishPatternLocked();
  return 0;
}

int Engine::setStepIn(int pattern, int ch, int step, bool on) {
  std::lock_guard lk(mu_);
  flushLocked();
  const Pattern* cur = findPattern(pattern);
  if (!cur) return -1;
  if (!findChannel(ch)) return kUnknownTrack;
  if (step < 0 || step >= cur->length) return -1;
  Pattern* p = editPattern(pattern);
  patternData(*p, ch)->steps[static_cast<size_t>(step)] = on ? 1 : 0;
  publishPatternLocked();
  return 0;
}

int Engine::setStepExIn(int pattern, int ch, int step, bool on, const StepProps& sp) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (pattern < 0) pattern = pattern_.current;
  const Pattern* cur = findPattern(pattern);
  if (!cur) return -1;
  if (!findChannel(ch)) return kUnknownTrack;
  if (step < 0 || step >= cur->length) return -1;
  Pattern* p = editPattern(pattern);
  PatternChannel* d = patternData(*p, ch);
  d->steps[static_cast<size_t>(step)] = on ? 1 : 0;
  if (d->stepProps.empty() && !sp.isDefault()) d->stepProps.resize(Channel::kMaxSteps);
  if (!d->stepProps.empty()) {
    d->stepProps[static_cast<size_t>(step)] = sp;
    if (std::all_of(d->stepProps.begin(), d->stepProps.end(), [](const StepProps& x) { return x.isDefault(); }))
      d->stepProps.clear();
  }
  publishPatternLocked();
  return 0;
}

int Engine::stepExIn(int pattern, int ch, int step, bool* on, StepProps* sp) {
  std::lock_guard lk(mu_);
  const Pattern* cur = findPattern(pattern);
  if (!cur || step < 0 || step >= Channel::kMaxSteps) return -1;
  if (!findChannel(ch)) return kUnknownTrack;
  *on = false;
  *sp = StepProps{};
  for (const PatternChannel& d : cur->channels)
    if (d.channel == ch) {
      *on = d.steps[static_cast<size_t>(step)] != 0;
      if (!d.stepProps.empty()) *sp = d.stepProps[static_cast<size_t>(step)];
    }
  return 0;
}

int Engine::addLayerChannel() {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel c;
  c.id = nextChannelId_++;
  c.kind = Channel::kLayer;
  pattern_.channels.push_back(std::move(c));
  publishPatternLocked();
  return pattern_.channels.back().id;
}

int Engine::setLayerChildren(int layer, const int* ids, int count) {
  if (count < 0 || count > 64 || (count > 0 && !ids)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* l = findChannel(layer);
  if (!l) return kUnknownTrack;
  if (l->kind != Channel::kLayer) return -1;
  std::vector<int> kids;
  for (int i = 0; i < count; ++i) {
    if (!findChannel(ids[i])) return kUnknownTrack;
    if (std::find(kids.begin(), kids.end(), ids[i]) == kids.end()) kids.push_back(ids[i]);
  }
  // Cycle: `layer` reachable from one of the new children.
  std::vector<int> todo = kids, seen;
  while (!todo.empty()) {
    const int id = todo.back();
    todo.pop_back();
    if (id == layer) return -2;
    if (std::find(seen.begin(), seen.end(), id) != seen.end()) continue;
    seen.push_back(id);
    if (const Channel* c = findChannel(id)) todo.insert(todo.end(), c->layerChildren.begin(), c->layerChildren.end());
  }
  findChannel(layer)->layerChildren = std::move(kids);
  publishPatternLocked();
  return 0;
}

int Engine::layerChildren(int layer, int* out, int cap) {
  if (cap < 0 || (cap > 0 && !out)) return -1;
  std::lock_guard lk(mu_);
  const Channel* l = findChannel(layer);
  if (!l) return kUnknownTrack;
  if (l->kind != Channel::kLayer) return -1;
  const int n = static_cast<int>(l->layerChildren.size());
  for (int i = 0; i < std::min(n, cap); ++i) out[i] = l->layerChildren[static_cast<size_t>(i)];
  return n;
}

int Engine::addPatternClip(int trackId, int pattern, int64_t start, int64_t length, int64_t offset) {
  if (start < 0 || length < 1 || offset < 0) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  if (!findPattern(pattern)) return -1;
  Track* t = findTrack(trackId);
  if (!t) return kUnknownTrack;
  Clip c;
  c.id = nextClipId_++;
  c.pattern = pattern;
  c.start = start;
  c.length = length;
  c.offset = offset;
  t->clips.push_back(std::move(c));
  publishLocked();
  return t->clips.back().id;
}

bool Engine::validTargetLocked(const AutoTarget& t) {
  switch (t.kind) {
    case kAutoChannelVolume:
    case kAutoChannelPan:
    case kAutoChannelPitch: return findChannel(t.a) != nullptr;
    case kAutoChannelModX:
    case kAutoChannelModY: {
      const Channel* c = findChannel(t.a);
      return c && (c->kind == Channel::kSampler || (c->instrument && c->instrument->type() == Instrument::kTriOsc));
    }
    case kAutoChannelLevelModX:
    case kAutoChannelLevelModY: {
      const Channel* c = findChannel(t.a);
      return c && (c->kind == Channel::kSampler || c->kind == Channel::kInstrument);
    }
    case kAutoChannelLevelPan:
    case kAutoChannelLevelVol: return findChannel(t.a) != nullptr;
    case kAutoInsertVolume:
    case kAutoInsertPan: return Mixer::validInsert(t.a);
    case kAutoSendLevel: return Mixer::validSend(t.a, t.b) && t.c == 0;  // the link may come later
    case kAutoFxParam: return t.c >= 0 && t.c < mixer_.fxParamCountAt(t.a, t.b);
    case kAutoSynthParam: {
      const Channel* c = findChannel(t.a);
      return c && c->kind == Channel::kSynth && t.b >= 0 && t.b < synth::kParamCount;
    }
    case kAutoInstrumentParam: {
      const Channel* c = findChannel(t.a);
      return c && c->kind == Channel::kInstrument && t.b >= 0 && t.b < c->instrument->paramCount();
    }
    case kAutoMasterVolume: return true;
    case kAutoTempo: return t.a == 0 && t.b == 0 && t.c == 0;
    default: return false;
  }
}

int Engine::automationCreate(AutoTarget t) {
  std::lock_guard lk(mu_);
  flushLocked();
  if (!validTargetLocked(t)) return -1;
  auto a = std::make_shared<Automation>();
  a->id = nextAutomationId_++;
  a->target = t;
  a->state = std::make_shared<AutoState>();
  std::vector<bool> used(model_.automations.size() + 1);
  int same = -1;
  for (const auto& o : model_.automations) {
    if (static_cast<size_t>(o->slot) < used.size()) used[static_cast<size_t>(o->slot)] = true;
    if (o->target == t) same = o->slot;
  }
  a->slot = same >= 0 ? same : static_cast<int>(std::find(used.begin(), used.end(), false) - used.begin());
  model_.automations.push_back(std::move(a));
  publishLocked();
  return model_.automations.back()->id;
}

int Engine::automationSetPoints(int id, const float* ticks, const float* v, const float* tension, const int* type,
                                int count) {
  if (count < 0 || count > 65536 || (count > 0 && (!ticks || !v))) return -1;
  std::vector<AutoPoint> pts(static_cast<size_t>(count));
  for (int i = 0; i < count; ++i) {
    AutoPoint& p = pts[static_cast<size_t>(i)];
    p.t = ticks[i];
    p.v = v[i];
    p.tension = tension ? tension[i] : 0.f;
    p.type = type ? type[i] : kCurveSingle;
    if (!(std::isfinite(ticks[i]) && ticks[i] >= 0.f) || !(p.v >= 0.f && p.v <= 1.f) ||
        !(p.tension >= -1.f && p.tension <= 1.f) || p.type < 0 || p.type >= kCurveCount)
      return -1;
  }
  std::stable_sort(pts.begin(), pts.end(), [](const AutoPoint& x, const AutoPoint& y) { return x.t < y.t; });
  std::lock_guard lk(mu_);
  flushLocked();
  for (auto& a : model_.automations)
    if (a->id == id) {
      auto copy = std::make_shared<Automation>(*a);
      copy->points = std::move(pts);
      a = std::move(copy);
      publishLocked();
      return 0;
    }
  return -1;
}

int Engine::automationDelete(int id) {
  std::lock_guard lk(mu_);
  flushLocked();
  auto& v = model_.automations;
  const auto it = std::find_if(v.begin(), v.end(), [id](const auto& a) { return a->id == id; });
  if (it == v.end()) return -1;
  v.erase(it);
  for (auto& t : model_.tracks) std::erase_if(t.clips, [id](const Clip& c) { return c.automation == id; });
  publishLocked();
  return 0;
}

int Engine::addAutomationClip(int trackId, int id, int64_t start, int64_t length, int64_t offset) {
  if (start < 0 || length < 1 || offset < 0) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  const auto& v = model_.automations;
  if (std::none_of(v.begin(), v.end(), [id](const auto& a) { return a->id == id; })) return -1;
  Track* t = findTrack(trackId);
  if (!t) return kUnknownTrack;
  Clip c;
  c.id = nextClipId_++;
  c.automation = id;
  c.start = start;
  c.length = length;
  c.offset = offset;
  t->clips.push_back(std::move(c));
  publishLocked();
  return t->clips.back().id;
}

float Engine::automationValue(AutoTarget t) {
  std::lock_guard lk(mu_);
  float best = -1.f;
  uint64_t stamp = 0;
  for (const auto& a : model_.automations) {
    if (!(a->target == t)) continue;
    const float v = a->state->value.load(std::memory_order_acquire);
    const uint64_t s = a->state->stamp.load(std::memory_order_acquire);
    if (v >= 0.f && s >= stamp) {
      best = v;
      stamp = s;
    }
  }
  return best;
}

void Engine::pushCommand(const Command& c) {
  std::lock_guard lk(mu_);
  pushCommandLocked(c);
}

void Engine::pushCommandLocked(const Command& c) {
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
    case LoadError::Corrupt:
    case LoadError::TooLong: return -3;
  }
  if (!r.buffer) return -3;
  std::lock_guard lk(mu_);
  flushLocked();
  Track* t = findTrack(trackId);
  if (!t) return kUnknownTrack;
  Clip c;
  c.id = nextClipId_++;
  c.buffer = r.buffer;
  c.source = r.buffer;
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
  c->start = start;
  refreshClipLocked(*c);  // tempo at the new start; same publish as the move
  if (dst != owner) {
    Clip moved = *c;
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

int Engine::clipRegion(int clipId, int64_t* offset, int64_t* length, int64_t* bufferFrames) {
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  if (!c) return -1;
  if (offset) *offset = c->offset;
  if (length) *length = c->length;
  if (bufferFrames) *bufferFrames = c->buffer ? c->buffer->frames : 0;
  return 0;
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

int Engine::play() {
  {
    std::lock_guard rl(recMu_);
    // A pass that just ended (Stop / lost input) may still be finishing: wait
    // for its writer so this Play records instead of silently playing, and
    // refuse if it takes long. By the clock: a sleep of 1 ms can take 15.
    const bool record = recOn_.load(std::memory_order_acquire);
    const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(kPassEndMs);
    const auto ending = [&] { return recorder_ && recorder_->finishing() && !recorder_->done(); };
    if (recorder_ || record) passNeedsOutput();
    while (record && ending() && std::chrono::steady_clock::now() < until) {
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
      passNeedsOutput();  // it may die, or be found stalled, only now
    }
    if (record && ending()) return kStillWriting;
    reapRecorderLocked();
    if (record && !recorder_) prepareRecorderLocked();
  }
  editPreviewStop();  // the song and the editor preview never play together
  pushCommand({CmdType::Play});
  return 0;
}
void Engine::stop() { stopAt(false); }
void Engine::pause() { stopAt(true); }
void Engine::stopAt(bool stay) {
  std::lock_guard rl(recMu_);
  if (recorder_) recorder_->markStopping();  // an immediate Play waits for this pass to end
  Command c{CmdType::Stop};
  c.enabled = stay;
  pushCommand(c);
  if (recorder_) passNeedsOutput();
}

int Engine::setBpm(double bpm) {
  if (!(bpm >= 10.0 && bpm <= 522.0)) return -1;  // Transport::setBpm rules
  Command c{CmdType::Bpm};
  c.bpm = bpm;
  pushCommand(c);
  std::lock_guard lk(mu_);
  bpm_ = bpm;
  if (!model_.tempo)  // frames stay put: their ticks change with the tempo
    for (auto& t : model_.tracks)
      for (auto& cl : t.clips) cl.tickFrame = cl.tickEndFrame = -1;
  mixer_.setTempo(bpm);
  refreshStretchLocked();
  applyLoopRegionLocked();
  return 0;
}

double Engine::tempoFpbAt(int64_t frame) const {
  const TempoMap* tm = current_->tempo.get();
  return tm ? 60.0 * sampleRate_ / tm->bpmAtStart(frame) : transport_.framesPerBeat();
}

double Engine::eventFpb(int offset) const { return tempoFpbAt(fxSongBase_ + offset); }

void Engine::setRenderTempoAt(int64_t frame) {
  tempoNextPos_ = -1;
  heldBpm_ = 0.0;
  mixer_.setRenderTempo(current_->tempo ? current_->tempo->bpmAtStart(frame) : 0.0);
}

int Engine::tempoTick(int n, double fpb) {
  if (!current_->tempo) {
    localFpb_ = fpb;
    tempoNextPos_ = -1;
    mixer_.setRenderTempo(0.0);
    return n;
  }
  const TempoMap& tm = *current_->tempo;
  int64_t pos = transport_.position();
  if (transport_.isPlaying() && exportEvents_) {
    // The transport wraps lazily (on the next advance): read where it plays.
    const bool loops = !songMode_ || transport_.loopEnabled();
    const int64_t start = songMode_ ? transport_.loopStart() : 0;
    const int64_t end = songMode_ ? transport_.loopEnd()
                                  : patLoopFrames(patCurrent_->find(patCurrent_->current), fpb);
    if (loops && pos >= end) pos = start;
    int64_t m = kAutoTick - pos % kAutoTick;
    if (loops) m = std::min(m, end - pos);
    n = static_cast<int>(std::min<int64_t>(n, m));
    if (pos != tempoNextPos_ || current_ != tempoLastSnap_ || pos % kAutoTick == 0) localBpm_ = tm.bpmAtStart(pos);
    tempoNextPos_ = pos + n;
    tempoLastSnap_ = current_;
    heldBpm_ = localBpm_;
  } else {  // stopped, or an export's tail: what rings out keeps its tempo
    localBpm_ = heldBpm_ > 0.0 ? heldBpm_ : tm.bpmAtStart(pos);
    tempoNextPos_ = -1;
  }
  localFpb_ = 60.0 * sampleRate_ / localBpm_;
  mixer_.setRenderTempo(localBpm_);
  return n;
}

namespace {
void anchorTicks(Clip& c, const TempoMap& m) {
  if (c.start != c.tickFrame) {
    c.tick = m.frameToTick(static_cast<double>(c.start));
    c.tickFrame = c.start;
  }
  if (c.start + c.length != c.tickEndFrame) {
    c.tickEnd = m.frameToTick(static_cast<double>(c.start + c.length));
    c.tickEndFrame = c.start + c.length;
  }
}
// Frames from the tick anchors under `m`; audio clips keep their length
// (their buffer decides it; a stretch swap rescales it).
void frameFromTicks(Clip& c, const TempoMap& m) {
  c.start = std::llround(m.tickToFrame(c.tick));
  if (c.pattern > 0 || c.automation > 0) {
    c.length = std::max<int64_t>(1, std::llround(m.tickToFrame(c.tickEnd)) - c.start);
    c.tickEndFrame = c.start + c.length;
  } else {
    c.tickEnd = m.frameToTick(static_cast<double>(c.start + c.length));
    c.tickEndFrame = c.start + c.length;
  }
  c.tickFrame = c.start;
}
}  // namespace

int64_t Engine::patLoopFrames(const Pattern* p, double fpb) const {
  const int64_t P = p ? patternFrames(*p, fpb) : patternFrames(*patCurrent_, fpb);
  const TempoMap* tm = current_->tempo.get();
  return tm ? std::max<int64_t>(1, Warp{tm, fpb}.real(P)) : P;
}

const TempoMap& Engine::mapLocked() {
  if (model_.tempo) return *model_.tempo;
  constMap_ = TempoMap(sampleRate_, bpm_);
  return constMap_;
}

void Engine::applyLoopRegionLocked() {
  if (loopRegion_[1] <= loopRegion_[0]) return;
  const TempoMap& m = mapLocked();
  Command c{CmdType::Loop};
  c.s = std::llround(m.tickToFrame(static_cast<double>(loopRegion_[0])));
  c.e = std::max(c.s + 1, static_cast<int64_t>(std::llround(m.tickToFrame(static_cast<double>(loopRegion_[1])))));
  c.enabled = true;
  pushCommandLocked(c);
}

int Engine::setTempoMap(const TempoMap::Point* pts, int n) {
  if (n < 0 || n > 65536 || (n > 0 && !pts)) return -1;
  for (int i = 0; i < n; ++i) {
    const auto& p = pts[i];
    if (!(p.tick >= 0.0) || !std::isfinite(p.tick) || !(p.bpm >= 10.0 && p.bpm <= 522.0)) return -1;
    if (p.curve != TempoMap::kLinear && p.curve != TempoMap::kStep) return -1;
    if (i > 0 && p.tick < pts[i - 1].tick) return -1;
  }
  std::lock_guard lk(mu_);
  flushLocked();
  // Clips keep their ticks: anchor under the old map, re-frame under the new
  // one, publish both in one snapshot.
  {
    const auto keep = model_.tempo;  // alive while anchoring
    const TempoMap& old = mapLocked();
    for (auto& t : model_.tracks)
      for (auto& c : t.clips) anchorTicks(c, old);
  }
  model_.tempo = n == 0 ? nullptr
                        : std::make_shared<const TempoMap>(sampleRate_, bpm_, std::vector<TempoMap::Point>(pts, pts + n));
  const TempoMap& now = mapLocked();
  for (auto& t : model_.tracks)
    for (auto& c : t.clips) frameFromTicks(c, now);
  publishLocked();
  refreshStretchLocked();
  applyLoopRegionLocked();
  return 0;
}

int Engine::setTimeSignatures(const TimeSigMap::Sig* sigs, int n) {
  if (n < 0 || n > 65536 || (n > 0 && !sigs)) return -1;
  for (int i = 0; i < n; ++i) {
    const auto& g = sigs[i];
    const bool den = g.den == 1 || g.den == 2 || g.den == 4 || g.den == 8 || g.den == 16 || g.den == 32;
    if (g.tick < 0 || g.num < 1 || g.num > 32 || !den) return -1;
    if (i > 0 && g.tick < sigs[i - 1].tick) return -1;
  }
  std::lock_guard lk(mu_);
  auto m = std::make_shared<const TimeSigMap>(std::vector<TimeSigMap::Sig>(sigs, sigs + n));
  model_.sigs = m->isDefault() ? nullptr : m;
  publishLocked();
  return 0;
}

int Engine::setLoopRegion(int64_t startTick, int64_t endTick) {
  if (startTick == 0 && endTick == 0) {
    {
      std::lock_guard lk(mu_);
      loopRegion_[0] = loopRegion_[1] = 0;
    }
    Command c{CmdType::Loop};
    c.s = 0;
    c.e = 1;
    c.enabled = false;
    pushCommand(c);
    return 0;
  }
  if (startTick < 0 || endTick <= startTick) return -1;
  std::lock_guard lk(mu_);
  loopRegion_[0] = startTick;
  loopRegion_[1] = endTick;
  applyLoopRegionLocked();
  return 0;
}


int Engine::placeClipTicks(int clipId, int trackId, double startTick, double lengthTicks) {
  if (!(startTick >= 0.0) || !std::isfinite(startTick) || !std::isfinite(lengthTicks)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Track* owner = nullptr;
  Clip* c = findClip(clipId, &owner);
  if (!c) return -1;
  Track* dst = findTrack(trackId);
  if (!dst) return kUnknownTrack;
  const TempoMap& m = mapLocked();
  anchorTicks(*c, m);
  const double len = lengthTicks > 0.0 ? lengthTicks : c->tickEnd - c->tick;
  c->tick = startTick;
  c->tickEnd = startTick + len;
  frameFromTicks(*c, m);
  refreshClipLocked(*c);  // tempo at the new start; same publish as the move
  if (dst != owner) {
    Clip moved = *c;
    owner->clips.erase(owner->clips.begin() + (c - owner->clips.data()));
    dst->clips.push_back(std::move(moved));
  }
  publishLocked();
  return 0;
}

int Engine::clipTicks(int clipId, double* startTick, double* lengthTicks) {
  std::lock_guard lk(mu_);
  Clip* c = findClip(clipId, nullptr);
  if (!c) return -1;
  anchorTicks(*c, mapLocked());
  *startTick = c->tick;
  *lengthTicks = c->tickEnd - c->tick;
  return 0;
}

double Engine::tickToFrame(double tick) {
  std::lock_guard lk(mu_);
  return mapLocked().tickToFrame(tick);
}

double Engine::frameToTick(double frame) {
  std::lock_guard lk(mu_);
  return mapLocked().frameToTick(frame);
}

int64_t Engine::barAtTick(int64_t tick) {
  std::lock_guard lk(mu_);
  return model_.sigs ? model_.sigs->barAtTick(tick) : TimeSigMap().barAtTick(tick);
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
  std::lock_guard lk(mu_);
  masterVolume_.set(std::clamp(v, 0.0f, 1.0f));
}

int Engine::setClipRegion(int clipId, int64_t offset, int64_t length) {
  std::lock_guard lk(mu_);
  flushLocked();
  Clip* c = findClip(clipId);
  const bool timed = c && (c->pattern > 0 || c->automation > 0);  // no buffer
  if (!c || (!c->buffer && !timed)) return -1;
  if (offset < 0 || length < 1) return -1;
  if (!timed && (offset > c->buffer->frames || length > c->buffer->frames - offset))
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
  refreshClipLocked(copy);  // tempo at the copy's start
  dst->clips.push_back(std::move(copy));  // may invalidate src; not used after
  publishLocked();
  return dst->clips.back().id;
}

int Engine::addChannel(const std::string& path) {
  LoadResult r = loadAudioFile(path, sampleRate_);  // slow I/O, outside the lock
  switch (r.error) {
    case LoadError::None: break;
    case LoadError::NotFound: return -1;
    case LoadError::Unsupported: return -2;
    case LoadError::Corrupt:
    case LoadError::TooLong: return -3;
  }
  if (!r.buffer) return -3;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel c;
  c.id = nextChannelId_++;
  c.buffer = r.buffer;
  c.source = r.buffer;
  pattern_.channels.push_back(std::move(c));
  publishPatternLocked();
  return pattern_.channels.back().id;
}

int Engine::setChannelSample(int ch, const std::string& path) {
  {
    std::lock_guard lk(mu_);
    Channel* c = findChannel(ch);
    if (!c) return kUnknownTrack;
    if (c->kind != Channel::kSampler) return -1;
  }
  LoadResult r = loadAudioFile(path, sampleRate_);  // slow I/O, outside the lock
  switch (r.error) {
    case LoadError::None: break;
    case LoadError::NotFound: return -1;
    case LoadError::Unsupported: return -2;
    case LoadError::Corrupt:
    case LoadError::TooLong: return -3;
  }
  if (!r.buffer) return -3;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  if (c->kind != Channel::kSampler) return -1;
  c->source = r.buffer;
  c->buffer = r.buffer;
  refreshChannelLocked(*c);
  publishPatternLocked();
  return 0;
}

int Engine::addInstrumentChannel(int type) {
  auto inst = createInstrument(type, sampleRate_);  // preallocated here
  if (!inst) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel c;
  c.id = nextChannelId_++;
  c.kind = type == Instrument::kSynth ? Channel::kSynth : Channel::kInstrument;
  c.instrument = std::move(inst);
  pattern_.channels.push_back(std::move(c));
  publishPatternLocked();
  return pattern_.channels.back().id;
}

int Engine::synthParam(int ch, int param, float value01) {
  if (param < 0 || param >= synth::kParamCount || !(value01 >= 0.f && value01 <= 1.f)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  if (c->kind != Channel::kSynth) return -1;
  return c->instrument->setParam(param, value01) ? 0 : -1;  // lock-free queue, no republish
}

int Engine::instrumentParam(int ch, int param, float value01) {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  return c->instrument && c->instrument->setParam(param, value01) ? 0 : -1;  // lock-free queue, no republish
}

float Engine::instrumentGet(int ch, int param) {
  constexpr float kNaN = std::numeric_limits<float>::quiet_NaN();
  int kind = 0;
  {
    std::lock_guard lk(mu_);
    const Channel* c = findChannel(ch);
    if (!c || !c->instrument || param < 0 || param >= c->instrument->paramCount()) return kNaN;
    kind = c->kind == Channel::kSynth ? kAutoSynthParam : kAutoInstrumentParam;
  }
  const float a = automationValue({kind, ch, param, 0});
  std::lock_guard lk(mu_);
  const Channel* c = findChannel(ch);
  if (!c) return kNaN;
  return a >= 0.f ? a : c->instrument->param(param);
}

int Engine::instrumentType(int ch) {
  std::lock_guard lk(mu_);
  const Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  return c->instrument ? c->instrument->type() : Instrument::kNone;
}

int Engine::findPadsLocked(int ch, DrumPads** out) {
  const Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  if (!c->instrument || c->instrument->type() != Instrument::kDrumPads) return -1;
  *out = static_cast<DrumPads*>(c->instrument.get());
  return 0;
}

int Engine::padSetLayer(int ch, int pad, int layer, const std::string* path, float velLo, float velHi) {
  constexpr int kBad = -4;
  if (pad < 0 || pad >= DrumPads::kPads || layer < 0 || layer >= DrumPads::kLayers || !(velLo >= 0.f) ||
      !(velHi <= 1.f) || !(velLo < velHi))
    return kBad;
  DrumPads* pads = nullptr;
  {
    std::lock_guard lk(mu_);
    if (const int r = findPadsLocked(ch, &pads)) return r == -1 ? kBad : r;
  }
  LoadResult r;
  if (path) {
    r = loadAudioFile(*path, sampleRate_);  // slow I/O, outside the lock
    switch (r.error) {
      case LoadError::None: break;
      case LoadError::NotFound: return -1;
      case LoadError::Unsupported: return -2;
      case LoadError::Corrupt:
      case LoadError::TooLong: return -3;
    }
    if (!r.buffer) return -3;
  }
  std::lock_guard lk(mu_);
  flushLocked();
  if (const int f = findPadsLocked(ch, &pads)) return f == -1 ? kBad : f;  // removed while loading
  return pads->setLayer(pad, layer, r.buffer, velLo, velHi) ? 0 : kBad;
}

int Engine::padClearLayer(int ch, int pad, int layer) {
  std::lock_guard lk(mu_);
  flushLocked();
  DrumPads* pads = nullptr;
  if (const int r = findPadsLocked(ch, &pads)) return r;
  return pads->clearLayer(pad, layer) ? 0 : -1;
}

int Engine::padSetInsert(int ch, int pad, int insert) {
  if (insert != -1 && !Mixer::validInsert(insert)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  DrumPads* pads = nullptr;
  if (const int r = findPadsLocked(ch, &pads)) return r;
  return pads->setInsert(pad, insert) ? 0 : -1;
}

int Engine::previewPad(int ch, int pad, float velocity) {
  if (pad < 0 || pad >= DrumPads::kPads || !(velocity >= 0.f && velocity <= 1.f)) return -1;
  {
    std::lock_guard lk(mu_);
    flushLocked();
    DrumPads* pads = nullptr;
    if (const int r = findPadsLocked(ch, &pads)) return r;
  }
  Command c{CmdType::PreviewPad};
  c.s = ch;
  c.e = pad;
  c.bpm = velocity;
  pushCommand(c);
  return 0;
}

int Engine::removeChannel(int ch) {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  pattern_.channels.erase(pattern_.channels.begin() + (c - pattern_.channels.data()));
  for (Channel& l : pattern_.channels) std::erase(l.layerChildren, ch);
  for (auto& slot : pattern_.patterns) {  // clone only patterns holding its data
    const auto has = [ch](const PatternChannel& d) { return d.channel == ch; };
    if (std::none_of(slot->channels.begin(), slot->channels.end(), has)) continue;
    auto copy = std::make_shared<Pattern>(*slot);
    std::erase_if(copy->channels, has);
    slot = std::move(copy);
  }
  publishPatternLocked();
  return 0;
}

// Validates, then applies `fn` to the channel and publishes.
#define MUSIAN_CHANNEL_SETTER(name, type, valid, apply) \
  int Engine::name(int ch, type v) {                    \
    if (!(valid)) return -1;                            \
    std::lock_guard lk(mu_);                            \
    flushLocked();                                      \
    Channel* c = findChannel(ch);                       \
    if (!c) return kUnknownTrack;                       \
    apply;                                              \
    publishPatternLocked();                             \
    return 0;                                           \
  }
MUSIAN_CHANNEL_SETTER(setChannelVolume, float, v >= 0.0f && v <= 1.25f, c->volume = v)
MUSIAN_CHANNEL_SETTER(setChannelPan, float, v >= -1.0f && v <= 1.0f, c->pan = v)
MUSIAN_CHANNEL_SETTER(setChannelMute, bool, true, c->mute = v)
MUSIAN_CHANNEL_SETTER(setChannelSolo, bool, true, c->solo = v)
#undef MUSIAN_CHANNEL_SETTER

namespace {
// Sampler param ranges (ids as in musian_engine.h); whole = integer/boolean.
struct ParamRange {
  float lo, hi;
  bool whole;
};
constexpr ParamRange kSamplerRanges[SamplerParams::kCount] = {
    {0, 1, false},     {0, 1, true},   {0, 1, false},     {0, 1, false}, {0, 1, true},  {0, 5, true},
    {0, 1, true},      {0, 127, true}, {-100, 100, false}, {-200, 200, false}, {0, 32, true}, {0, 1, true},
    {0, 1, true},      {0, 2000, false}, {0, 32, true},  {0, 32, true}};

float getSamplerParam(const SamplerParams& p, int param) {
  switch (param) {
    case 0: return p.startOffset;
    case 1: return p.loopOn ? 1.f : 0.f;
    case 2: return p.loopStart;
    case 3: return p.loopEnd;
    case 4: return p.pingPong ? 1.f : 0.f;
    case 5: return static_cast<float>(p.declick);
    case 6: return p.reverse ? 1.f : 0.f;
    case 7: return static_cast<float>(p.rootNote);
    case 8: return p.fineCents;
    case 9: return p.pitchCents;
    case 10: return static_cast<float>(p.maxVoices);
    case 11: return p.mono ? 1.f : 0.f;
    case 12: return p.porta ? 1.f : 0.f;
    case 13: return p.slideMs;
    case 14: return static_cast<float>(p.cutGroup);
    default: return static_cast<float>(p.cutBy);
  }
}

void putSamplerParam(SamplerParams& p, int param, float v) {
  const int i = static_cast<int>(v);
  switch (param) {
    case 0: p.startOffset = v; break;
    case 1: p.loopOn = i != 0; break;
    case 2: p.loopStart = v; break;
    case 3: p.loopEnd = v; break;
    case 4: p.pingPong = i != 0; break;
    case 5: p.declick = i; break;
    case 6: p.reverse = i != 0; break;
    case 7: p.rootNote = i; break;
    case 8: p.fineCents = v; break;
    case 9: p.pitchCents = v; break;
    case 10: p.maxVoices = i; break;
    case 11: p.mono = i != 0; break;
    case 12: p.porta = i != 0; break;
    case 13: p.slideMs = v; break;
    case 14: p.cutGroup = i; break;
    default: p.cutBy = i; break;
  }
}
}  // namespace

int Engine::setSamplerParam(int ch, int param, float v) {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return -1;
  if (param < 0 || param >= SamplerParams::kCount) return -2;
  const ParamRange& r = kSamplerRanges[param];
  if (!(v >= r.lo && v <= r.hi) || (r.whole && std::floor(v) != v)) return -3;
  putSamplerParam(c->sampler, param, v);
  publishPatternLocked();
  return 0;
}

float Engine::samplerParam(int ch, int param) {
  constexpr float kNaN = std::numeric_limits<float>::quiet_NaN();
  if (param < 0 || param >= SamplerParams::kCount) return kNaN;
  if (param == 9) {  // pitch: the live automated value while automation targets it
    const float a = automationValue({kAutoChannelPitch, ch, 0, 0});
    std::lock_guard lk(mu_);
    const Channel* c = findChannel(ch);
    if (!c) return kNaN;
    return a >= 0.f ? (a * 2.f - 1.f) * 200.f : c->sampler.pitchCents;
  }
  std::lock_guard lk(mu_);
  const Channel* c = findChannel(ch);
  return c ? getSamplerParam(c->sampler, param) : kNaN;
}

namespace {
// Misc params (ids as in musian_engine.h).
constexpr ParamRange kMiscRanges[ChannelMisc::kCount] = {
    {-1, 1, false}, {0, 2, false},   {-1, 1, false},  {-1, 1, false}, {0, 1, false},  {0, 1, false},
    {0, 1, false},  {0, 5, true},    {0.25f, 16, false}, {0, 1, false}, {1, 4, true},  {0, 8, true},
    {1, 8, true},   {0, 10, true},   {0, 16, false},  {0, 1, false},  {-1, 1, false}, {0, 1, true},
    {-1, 1, false}, {-12, 12, true}, {-1, 1, false},  {-1, 1, false}, {-1, 1, false}, {-1, 1, false},
    {-1, 1, false}, {-1, 1, false},  {-1, 1, false},  {-1, 1, false}};
// Mod X / Mod Y params: sampler channels only.
bool samplerOnlyMisc(int param) {
  return param == 2 || param == 3 || param == 18 || param == 22 || param == 23 || param == 26 || param == 27;
}
float* miscField(ChannelMisc& m, int param, int** asInt, bool** asBool) {
  *asInt = nullptr;
  *asBool = nullptr;
  switch (param) {
    case 0: return &m.levelPan;
    case 1: return &m.levelVol;
    case 2: return &m.levelModX;
    case 3: return &m.levelModY;
    case 4: return &m.gate;
    case 5: return &m.shift;
    case 6: return &m.swing;
    case 7: *asInt = &m.arpDir; return nullptr;
    case 8: return &m.arpSpeed;
    case 9: return &m.arpGate;
    case 10: *asInt = &m.arpRange; return nullptr;
    case 11: *asInt = &m.arpChord; return nullptr;
    case 12: *asInt = &m.arpRepeat; return nullptr;
    case 13: *asInt = &m.echoCount; return nullptr;
    case 14: return &m.echoTime;
    case 15: return &m.echoFeedback;
    case 16: return &m.echoPan;
    case 17: *asBool = &m.echoPingPong; return nullptr;
    case 18: return &m.echoModX;
    case 19: *asInt = &m.echoPitch; return nullptr;
    default:
      return param < 24 ? &m.keyTrack[static_cast<size_t>(param - 20)] : &m.velTrack[static_cast<size_t>(param - 24)];
  }
}
// Level automation kinds and their value mapping (v 0..1).
constexpr int kLevelKinds[4] = {kAutoChannelLevelPan, kAutoChannelLevelVol, kAutoChannelLevelModX,
                                kAutoChannelLevelModY};
float levelOf(int i, float v) { return i == 1 ? v * 2.f : v * 2.f - 1.f; }
}  // namespace

int Engine::setMiscParam(int ch, int param, float v) {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return -1;
  if (param < 0 || param >= ChannelMisc::kCount || (c->kind == Channel::kSynth && samplerOnlyMisc(param))) return -2;
  const ParamRange& r = kMiscRanges[param];
  if (!(v >= r.lo && v <= r.hi) || (r.whole && std::floor(v) != v)) return -3;
  int* i = nullptr;
  bool* b = nullptr;
  if (float* f = miscField(c->misc, param, &i, &b)) *f = v;
  else if (i) *i = static_cast<int>(v);
  else *b = v != 0.f;
  publishPatternLocked();
  return 0;
}

float Engine::miscParam(int ch, int param) {
  constexpr float kNaN = std::numeric_limits<float>::quiet_NaN();
  if (param < 0 || param >= ChannelMisc::kCount) return kNaN;
  // Levels: the live automated value while automation targets it.
  const float a = param < 4 ? automationValue({kLevelKinds[param], ch, 0, 0}) : -1.f;
  std::lock_guard lk(mu_);
  Channel* c = findChannel(ch);
  if (!c || (c->kind == Channel::kSynth && samplerOnlyMisc(param))) return kNaN;
  if (a >= 0.f) return levelOf(param, a);
  int* i = nullptr;
  bool* b = nullptr;
  if (const float* f = miscField(c->misc, param, &i, &b)) return *f;
  if (i) return static_cast<float>(*i);
  return *b ? 1.f : 0.f;
}

int Engine::noteFxDropped(int ch) {
  {
    std::lock_guard lk(mu_);
    if (!findChannel(ch)) return -1;
  }
  int n = 0;
  bool bound = false;
  for (int i = 0; i < kNoteFxSlots; ++i)
    bound = bound || noteFx_[static_cast<size_t>(i)].channel.load(std::memory_order_acquire) == ch;
  if (!bound && noSlot(ch)) return -2;
  for (int i = 0; i < kNoteFxSlots; ++i)
    if (noteFx_[static_cast<size_t>(i)].channel.load(std::memory_order_acquire) == ch)
      n += noteFx_[static_cast<size_t>(i)].dropped.load(std::memory_order_relaxed);
  return n;
}

int Engine::setStep(int ch, int step, bool on) {
  int cur;
  {
    std::lock_guard lk(mu_);
    cur = pattern_.current;
  }
  return setStepIn(cur, ch, step, on);
}

int Engine::setPatternLength(int steps) {
  int cur;
  {
    std::lock_guard lk(mu_);
    cur = pattern_.current;
  }
  return setPatternLengthOf(cur, steps);
}

int Engine::setPanLaw(int law) {
  if (law != PanLaw::kCircular && law != PanLaw::kTriangular) return -1;
  std::lock_guard lk(mu_);
  if (model_.panLaw == law) return 0;
  model_.panLaw = law;
  publishLocked();
  return 0;
}

int Engine::setSwing(float swing) {
  if (!(swing >= 0.0f && swing <= 1.0f)) return -1;  // also rejects NaN
  std::lock_guard lk(mu_);
  flushLocked();
  pattern_.swing = swing;
  publishPatternLocked();
  return 0;
}

int Engine::setSongMode(bool song) {
  Command c{CmdType::SongMode};
  c.enabled = song;
  pushCommand(c);
  return 0;
}

int Engine::previewChannel(int ch) {
  {
    std::lock_guard lk(mu_);
    flushLocked();
    if (!findChannel(ch)) return kUnknownTrack;
  }
  Command c{CmdType::Preview};
  c.s = ch;
  pushCommand(c);
  return 0;
}

int Engine::stretchCachedForClip(int clipId) {
  std::lock_guard lk(mu_);
  Clip* c = findClip(clipId);
  return c ? stretch_.cachedFor(c->source.get()) : -1;
}

double Engine::stretchRatioLocked(double originalBpm, double bpm) const {
  if (bpm <= 0.0) bpm = bpm_;
  if (!stretchEnabled_ || !(originalBpm > 0.0) || !(bpm > 0.0)) return 1.0;
  return originalBpm / bpm;
}

namespace {
bool isUnity(double ratio) { return std::fabs(ratio - 1.0) < 1e-6; }

// The buffer `item` should play now: its source at ratio 1, a cached stretch,
// or (miss: job queued) the buffer it already has.
template <class Item>
std::shared_ptr<const AudioBuffer> playableFor(const Item& item, double ratio, StretchCache& cache) {
  if (!item.source) return item.buffer;
  if (isUnity(ratio)) return item.source;
  auto s = cache.lookup(item.source, ratio);
  return s ? s : item.buffer;
}
}  // namespace

double Engine::clipStretchRatioLocked(const Clip& c) const {
  if (!(c.originalBpm > 0.0)) return 1.0;
  // Offline stretch: a clip follows the tempo at its start (known limit).
  const double local = model_.tempo ? model_.tempo->bpmAtStart(c.start) : 0.0;
  return stretchRatioLocked(c.originalBpm, local);
}

std::vector<StretchCache::Use> Engine::stretchUsesLocked(bool clips) const {
  std::vector<StretchCache::Use> uses;
  auto add = [&](const std::shared_ptr<const AudioBuffer>& source, double ratio) {
    if (source && !isUnity(ratio)) uses.emplace_back(source, ratio);
  };
  if (clips)
    for (const auto& t : model_.tracks)
      for (const auto& c : t.clips) add(c.source, clipStretchRatioLocked(c));
  for (const auto& c : pattern_.channels) add(c.source, stretchRatioLocked(c.originalBpm));
  return uses;
}

void Engine::syncStretchUseLocked() { stretch_.setInUse(stretchUsesLocked(true)); }

bool Engine::refreshClipLocked(Clip& c) {
  auto next = playableFor(c, clipStretchRatioLocked(c), stretch_);
  if (!next || next == c.buffer) return false;
  const int64_t oldF = c.buffer ? std::max<int64_t>(c.buffer->frames, 1) : 1;
  const int64_t newF = next->frames;
  const double k = static_cast<double>(newF) / static_cast<double>(oldF);
  int64_t off = std::llround(static_cast<double>(c.offset) * k);
  int64_t len = std::llround(static_cast<double>(c.length) * k);
  off = std::clamp<int64_t>(off, 0, std::max<int64_t>(newF - 1, 0));
  len = std::clamp<int64_t>(len, 1, std::max<int64_t>(newF - off, 1));
  c.buffer = std::move(next);
  c.offset = off;
  c.length = len;
  stretchGen_.fetch_add(1, std::memory_order_acq_rel);  // any swap: the app re-reads the region
  return true;
}

bool Engine::refreshChannelLocked(Channel& c) {
  auto next = playableFor(c, stretchRatioLocked(c.originalBpm), stretch_);
  if (!next || next == c.buffer) return false;
  c.buffer = std::move(next);
  return true;
}

void Engine::refreshStretchLocked() {
  flushLocked();
  syncStretchUseLocked();  // stale ratios out first: their queued jobs are dropped
  bool clips = false, chans = false;
  for (auto& t : model_.tracks)
    for (auto& c : t.clips) clips |= refreshClipLocked(c);
  for (auto& c : pattern_.channels) chans |= refreshChannelLocked(c);
  if (clips) publishLocked();
  if (chans) publishPatternLocked();
}

void Engine::onStretchReady() {
  std::lock_guard lk(mu_);
  refreshStretchLocked();
  stretchGen_.fetch_add(1, std::memory_order_acq_rel);
}

int Engine::setStretchEnabled(bool on) {
  std::lock_guard lk(mu_);
  stretchEnabled_ = on;
  refreshStretchLocked();
  return 0;
}

int Engine::setOriginalBpm(int id, bool isChannel, double bpm) {
  if (!(bpm == 0.0 || (bpm >= 20.0 && bpm <= 999.0))) return -1;  // also rejects NaN
  std::lock_guard lk(mu_);
  flushLocked();
  if (isChannel) {
    Channel* c = findChannel(id);
    if (!c) return kUnknownTrack;
    c->originalBpm = bpm;
    syncStretchUseLocked();
    if (refreshChannelLocked(*c)) publishPatternLocked();
  } else {
    Clip* c = findClip(id);
    if (!c) return kUnknownTrack;
    c->originalBpm = bpm;
    syncStretchUseLocked();
    if (refreshClipLocked(*c)) publishLocked();
  }
  return 0;
}

void Engine::masterPeak(float* l, float* r) {
  const float pl = peakL_.exchange(0.f);
  const float pr = peakR_.exchange(0.f);
  if (l) *l = pl;
  if (r) *r = pr;
}

int Engine::setInsertEq(int i, int band, float freq, float gainDb) {
  std::lock_guard lk(mu_);  // mixer EQ control state is single-writer
  return mixer_.setEq(i, band, freq, gainDb);
}

int Engine::setInsertEqQ(int i, int band, float q) {
  std::lock_guard lk(mu_);
  return mixer_.setEqQ(i, band, q);
}
int Engine::setInsertDelay(int i, float ms) {
  std::lock_guard lk(mu_);
  return mixer_.setDelay(i, ms);
}

int Engine::fxSet(int i, int slot, int type) {
  std::lock_guard lk(mu_);
  return mixer_.setFx(i, slot, type);
}
int Engine::fxParam(int i, int slot, int param, float v01) {
  std::lock_guard lk(mu_);
  return mixer_.setFxParam(i, slot, param, v01);
}
int Engine::fxMix(int i, int slot, float mix) {
  std::lock_guard lk(mu_);
  return mixer_.setFxMix(i, slot, mix);
}
int Engine::fxEnable(int i, int slot, bool on) {
  std::lock_guard lk(mu_);
  return mixer_.setFxEnabled(i, slot, on);
}
int Engine::fxSlotsEnable(int i, bool on) {
  std::lock_guard lk(mu_);
  return mixer_.setSlotsEnabled(i, on);
}
int Engine::fxMove(int i, int from, int to) {
  std::lock_guard lk(mu_);
  return mixer_.moveFx(i, from, to);
}

int Engine::mixerSend(int src, int dst, float level, bool sidechain) {
  std::lock_guard lk(mu_);
  return mixer_.setSend(src, dst, level, sidechain);
}
int Engine::scopeWatch(int i, int slot, bool on) {
  std::lock_guard lk(mu_);
  return mixer_.watchScope(i, slot, on, [this] { quiesce(); });
}

int Engine::scopeRead(int i, int slot, int64_t* pos, float* lr, int frames) {
  if (!pos || !lr || frames < 0) return -1;
  std::lock_guard lk(mu_);
  ScopeSource* s = mixer_.scopeSource(i, slot);
  if (!s) return -1;
  if (!scopeLive(*s) && *pos < 0) return 0;  // at rest: not the last frames again
  return s->tap.read(pos, lr, frames);
}

int Engine::scopeSpectrum(int i, int slot, float* db, int bins, int fftSize) {
  if (!db || bins < 2 || bins > 4096 || !SpectrumAnalyzer::validSize(fftSize)) return -1;
  std::lock_guard lk(mu_);
  ScopeSource* s = mixer_.scopeSource(i, slot);
  if (!s) return -1;
  if (!scopeLive(*s)) {
    std::fill_n(db, bins, kFloorDb);
    return 0;
  }
  scopeBuf_.assign(static_cast<size_t>(fftSize) * 2, 0.f);
  int64_t pos = -1;
  const int n = s->tap.read(&pos, scopeBuf_.data(), fftSize);
  // Just watched: what there is, at the end of the window.
  if (n < fftSize) std::rotate(scopeBuf_.begin(), scopeBuf_.begin() + static_cast<ptrdiff_t>(n) * 2, scopeBuf_.end());
  return spectrum_[static_cast<size_t>(SpectrumAnalyzer::sizeIndex(fftSize))].compute(scopeBuf_.data(), fftSize, sampleRate_, db, bins) ? bins : -1;
}

void Engine::measure(ScopeSource& s) {
  const ScopedFlushDenormals ftz;  // filter tails
  constexpr int kBlock = 4096;
  scopeBuf_.resize(static_cast<size_t>(kBlock) * 2);
  const auto [end, splice, count] = s.tap.state();  // what comes meanwhile waits
  const auto splices = static_cast<uint16_t>(count - s.splices);
  const auto upTo = [&](int64_t to) {
    while (s.loudnessPos < to) {
      const int64_t want = s.loudnessPos;
      const int n = s.tap.read(&s.loudnessPos, scopeBuf_.data(), static_cast<int>(std::min<int64_t>(kBlock, to - want)));
      if (n <= 0) return;
      if (s.loudnessPos - n != want) s.loudness.gap();  // read too late
      s.loudness.process(scopeBuf_.data(), n);
    }
  };
  if (splices > 0) {
    // Only the place of the last one is known: with more, what lies between is left out.
    if (splices == 1) upTo(splice);
    s.loudnessPos = std::max(s.loudnessPos, splice);
    s.loudness.gap();
    s.splices = count;
  }
  upTo(end);
}

int Engine::loudness(int i, int slot, LoudnessMeter::Values* out) {
  if (!out) return -1;
  std::lock_guard lk(mu_);
  ScopeSource* s = mixer_.scopeSource(i, slot);
  if (!s) return -1;
  measure(*s);
  *out = s->loudness.values();
  if (scopeLive(*s)) return 1;
  LoudnessMeter::Values rest;
  rest.integrated = out->integrated;
  rest.truePeak = out->truePeak;
  *out = rest;
  return 0;
}

int Engine::loudnessReset(int i, int slot) {
  std::lock_guard lk(mu_);
  ScopeSource* s = mixer_.scopeSource(i, slot);
  if (!s) return -1;
  measure(*s);
  s->loudness.reset();
  return 0;
}

std::vector<Engine::LoadItem> Engine::cpuItems() {
  std::vector<LoadItem> items;
  std::lock_guard lk(mu_);
  if (!load_.detailed()) return items;
  const auto add = [&](LoadItem::Kind kind, int id, int slot, float load) {
    if (load > 0.f) items.push_back({kind, id, slot, load});
  };
  for (const Channel& c : pattern_.channels) add(LoadItem::kChannel, c.id, -1, load_.channel(c.id));
  for (int i = 0; i < Mixer::kInserts; ++i) {
    add(LoadItem::kInsert, i, -1, load_.insert(i));
    for (int s = 0; s < Mixer::kSlots; ++s) add(LoadItem::kEffect, i, s, mixer_.fxLoad(i, s));
  }
  std::stable_sort(items.begin(), items.end(), [](const LoadItem& a, const LoadItem& b) { return a.load > b.load; });
  return items;
}

float Engine::fxSmoothedForTest(int i, int slot, int k) {
  const Effect* e = mixer_.audioFxForTest(i, slot);
  return e ? e->smoothedForTest(k) : -1.f;
}
int Engine::mixerSendPre(int src, int dst, bool pre) {
  std::lock_guard lk(mu_);
  return mixer_.setSendPre(src, dst, pre);
}
int Engine::mixerToMaster(int i, bool on) {
  std::lock_guard lk(mu_);
  return mixer_.setToMaster(i, on);
}

int Engine::routeChannel(int ch, int insert) {
  if (!Mixer::validInsert(insert)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return kUnknownTrack;
  c->insert = insert;
  publishPatternLocked();
  return 0;
}

int Engine::routeTrack(int trackId, int insert) {
  if (!Mixer::validInsert(insert)) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  Track* t = findTrack(trackId);
  if (!t) return kUnknownTrack;
  t->insert = insert;
  publishLocked();
  return 0;
}

void Engine::render(float* out, int frames) {
  if (!out || frames <= 0) return;
  const ScopedFlushDenormals ftz;  // EQ tails must not go denormal
  for (rendered_ = 0; frames > 0;) {
    const int n = renderBlock(out, std::min(frames, kMaxBlock));
    rendered_ += n;
    out += static_cast<size_t>(n) * 2;
    frames -= n;
  }
}

int Engine::setChannelNotes(int ch, const int32_t* start, const int32_t* length,
                            const uint8_t* pitch, const float* velocity, const uint8_t* muted,
                            int count) {
  int cur;
  {
    std::lock_guard lk(mu_);
    cur = pattern_.current;
  }
  return setChannelNotesIn(cur, ch, start, length, pitch, velocity, muted, count);
}

int Engine::setChannelNotesIn(int pattern, int ch, const int32_t* start, const int32_t* length,
                              const uint8_t* pitch, const float* velocity, const uint8_t* muted,
                              int count) {
  if (count < 0 || count > 4096) return -1;
  if (count > 0 && (!start || !length || !pitch || !velocity)) return -1;
  if (pattern < 0) return -1;
  std::vector<Note> notes(static_cast<size_t>(count));
  for (int i = 0; i < count; ++i) {
    const float v = velocity[i];
    if (start[i] < 0 || length[i] < 1 || pitch[i] > 127 || !(v >= 0.f && v <= 1.f)) return -1;
    Note& n = notes[static_cast<size_t>(i)];
    n.start = start[i];
    n.length = length[i];
    n.pitch = pitch[i];
    n.velocity = v;
    n.muted = muted && muted[i] != 0;
  }
  return setChannelNoteList(pattern, ch, std::move(notes));
}

int Engine::setChannelNoteList(int pattern, int ch, std::vector<Note> notes) {
  if (notes.size() > 4096) return -1;
  std::lock_guard lk(mu_);
  flushLocked();
  if (pattern < 0) pattern = pattern_.current;
  if (!findPattern(pattern)) return -1;
  if (!findChannel(ch)) return kUnknownTrack;
  patternData(*editPattern(pattern), ch)->notes = std::move(notes);  // copied into the snapshot here, not on the audio thread
  publishPatternLocked();
  return 0;
}

int Engine::previewNote(int ch, int pitch, float velocity) {
  {
    std::lock_guard lk(mu_);
    flushLocked();
    if (!findChannel(ch)) return kUnknownTrack;
  }
  if (pitch < 0 || pitch > 127 || !(velocity >= 0.f && velocity <= 1.f)) return -1;
  Command c{CmdType::PreviewNote};
  c.s = ch;
  c.e = pitch;
  c.bpm = velocity;
  pushCommand(c);
  return 0;
}

void Engine::renderOffline(float* out, int frames) {
  if (deviceRunning()) {
    if (out && frames > 0) std::memset(out, 0, sizeof(float) * static_cast<size_t>(frames) * 2);
    return;
  }
  renderGuarded(out, frames, false);
}

void Engine::renderGuarded(float* out, int frames, bool timed) {
  if (!out || frames <= 0) return;
  audioBusy_.store(true, std::memory_order_seq_cst);
  if (exportOwns_.load(std::memory_order_seq_cst)) {  // exporting: never touch render state
    audioBusy_.store(false, std::memory_order_release);
    std::memset(out, 0, sizeof(float) * static_cast<size_t>(frames) * 2);
    return;
  }
  if (load_.begin()) mixer_.closeLoads(0.0);
  if (timed) live_->beginCallback(frames, liveNow_());
  else live_->beginUntimed();
  render(out, frames);
  if (const double window = load_.end(frames); window > 0.0) mixer_.closeLoads(window);
  audioBusy_.store(false, std::memory_order_release);
}

namespace {
const Channel* channelIn(const PatternSnapshot* s, int id) {
  if (!s) return nullptr;
  for (const Channel& c : s->channels)
    if (c.id == id) return &c;
  return nullptr;
}
}  // namespace

namespace {
// INS params: envelope ids 0..11 (targets 1..4), LFO ids 20..26 (targets
// 0..4), channel ids 0..2 (target 5).
constexpr ParamRange kEnvRanges[12] = {{0, 1, true},  {0, 1, false}, {0, 1, false}, {0, 1, false},
                                       {0, 1, false}, {0, 1, false}, {0, 1, false}, {-1, 1, false},
                                       {-1, 1, false}, {-1, 1, false}, {-1, 1, false}, {0, 1, true}};
constexpr ParamRange kLfoRanges[7] = {{-1, 1, false}, {0, 1, false}, {0, 1, false}, {0, 1, false},
                                      {0, 2, true},   {0, 1, true},  {0, 1, true}};
constexpr ParamRange kFilterRanges[3] = {{0, 1, false}, {0, 1, false}, {0, 7, true}};
constexpr int kInsFilterTarget = InsParams::kTargets;

// Pointer to the float/int/bool field and its range; null = bad target/param.
struct InsField {
  float* f = nullptr;
  int* i = nullptr;
  bool* b = nullptr;
  const ParamRange* r = nullptr;
};
InsField insField(InsParams& p, int target, int param) {
  InsField x;
  if (target == kInsFilterTarget) {
    if (param < 0 || param > 2) return x;
    x.r = &kFilterRanges[param];
    if (param == 0) x.f = &p.modX;
    else if (param == 1) x.f = &p.modY;
    else x.i = &p.filterType;
    return x;
  }
  if (target < 0 || target >= InsParams::kTargets) return x;
  if (param >= 0 && param < 12) {
    if (target == InsParams::kPan) return x;
    InsEnvelope& e = p.env[static_cast<size_t>(target)];
    x.r = &kEnvRanges[param];
    switch (param) {
      case 0: x.b = &e.on; break;
      case 1: x.f = &e.delay; break;
      case 2: x.f = &e.attack; break;
      case 3: x.f = &e.hold; break;
      case 4: x.f = &e.decay; break;
      case 5: x.f = &e.sustain; break;
      case 6: x.f = &e.release; break;
      case 7: x.f = &e.attackTension; break;
      case 8: x.f = &e.decayTension; break;
      case 9: x.f = &e.releaseTension; break;
      case 10: x.f = &e.amount; break;
      default: x.b = &e.tempo; break;
    }
    return x;
  }
  if (param >= 20 && param <= 26) {
    InsLfo& l = p.lfo[static_cast<size_t>(target)];
    x.r = &kLfoRanges[param - 20];
    switch (param) {
      case 20: x.f = &l.amount; break;
      case 21: x.f = &l.speed; break;
      case 22: x.f = &l.delay; break;
      case 23: x.f = &l.attack; break;
      case 24: x.i = &l.shape; break;
      case 25: x.b = &l.tempo; break;
      default: x.b = &l.global; break;
    }
  }
  return x;
}
}  // namespace

int Engine::setInsParam(int ch, int target, int param, float v) {
  std::lock_guard lk(mu_);
  flushLocked();
  Channel* c = findChannel(ch);
  if (!c) return -1;
  const InsField x = insField(c->sampler.ins, target, param);
  if (!x.r) return -2;
  if (!(v >= x.r->lo && v <= x.r->hi) || (x.r->whole && std::floor(v) != v)) return -3;
  if (x.f) *x.f = v;
  else if (x.i) *x.i = static_cast<int>(v);
  else *x.b = v != 0.f;
  publishPatternLocked();
  return 0;
}

float Engine::insParam(int ch, int target, int param) {
  constexpr float kNaN = std::numeric_limits<float>::quiet_NaN();
  InsParams probe;
  if (!insField(probe, target, param).r) return kNaN;
  if (target == kInsFilterTarget && param < 2) {  // the live automated value while automation targets it
    const float a = automationValue({param == 0 ? kAutoChannelModX : kAutoChannelModY, ch, 0, 0});
    if (a >= 0.f) {
      std::lock_guard lk(mu_);
      return findChannel(ch) ? a : kNaN;
    }
  }
  std::lock_guard lk(mu_);
  Channel* c = findChannel(ch);
  if (!c) return kNaN;
  const InsField x = insField(c->sampler.ins, target, param);
  return x.f ? *x.f : x.i ? static_cast<float>(*x.i) : (*x.b ? 1.f : 0.f);
}

float Engine::swingOf(int ch, float patternSwing) const {
  const Channel* c = channelIn(patCurrent_, ch);
  return c && c->misc.swing > patternSwing ? c->misc.swing : patternSwing;
}

NoteFx* Engine::noteFxSlot(int ch, bool create) {
  NoteFx* free = nullptr;
  for (int i = 0; i < kNoteFxSlots; ++i) {
    NoteFx& f = noteFx_[static_cast<size_t>(i)];
    const int id = f.channel.load(std::memory_order_relaxed);
    if (id == ch) return &f;
    if (id == 0 && !free) free = &f;
  }
  if (!create) return nullptr;
  if (!free) {  // every slot taken: the channel plays dry (reported by noteFxDropped)
    markNoSlot(ch, true);
    return nullptr;
  }
  markNoSlot(ch, false);
  free->reset();
  free->dropped.store(0, std::memory_order_relaxed);
  free->channel.store(ch, std::memory_order_release);
  return free;
}

void Engine::markNoSlot(int ch, bool refused) {
  int at = -1;
  for (int i = 0; i < kNoSlotIds; ++i)
    if (fxNoSlot_[static_cast<size_t>(i)].load(std::memory_order_relaxed) == ch) at = i;
  if (!refused) {
    if (at >= 0) fxNoSlot_[static_cast<size_t>(at)].store(0, std::memory_order_relaxed);
    return;
  }
  if (at >= 0) return;
  for (int i = 0; i < kNoSlotIds && at < 0; ++i)
    if (fxNoSlot_[static_cast<size_t>(i)].load(std::memory_order_relaxed) == 0) at = i;
  if (at < 0) at = fxNoSlotNext_++ % kNoSlotIds;
  fxNoSlot_[static_cast<size_t>(at)].store(ch, std::memory_order_relaxed);
}

bool Engine::noSlot(int ch) const {
  for (const auto& id : fxNoSlot_)
    if (id.load(std::memory_order_relaxed) == ch) return true;
  return false;
}

Engine::LastPitch* Engine::lastPitchOf(int ch) {
  LastPitch* free = nullptr;
  for (LastPitch& l : lastPitch_) {
    if (l.channel == ch) return &l;
    if (l.channel == 0 && !free) free = &l;
  }
  if (!free) free = &lastPitch_[static_cast<size_t>(ch) % kLastPitchSlots];  // full: reuse one
  *free = LastPitch{};
  free->channel = ch;
  return free;
}

void Engine::resetNoteFx(bool keepLive) {
  for (LastPitch& l : lastPitch_) l = LastPitch{};
  patRendered_ = patLooped_ = false;  // wrapped step hits wait for a real pattern pass
  for (int i = 0; i < kNoteFxSlots; ++i)
    if (NoteFx& f = noteFx_[static_cast<size_t>(i)]; keepLive) f.seek(fxClock_);
    else f.reset();
  for (auto& id : fxNoSlot_) id.store(0, std::memory_order_relaxed);  // refused channels retry
}

void Engine::noteOnChannel(int ch, int offset, int pitch, float velocity, int64_t lengthFrames, bool isStep,
                           bool fx, const Note* np, const StepProps* sp, int64_t hitLen, int depth, uint32_t live) {
  const Channel* c = channelIn(patCurrent_, ch);
  if (!c) return;
  autoHold_ = false;
  if (c->kind == Channel::kLayer) {  // triggers its children (acyclic; depth guards anyway)
    if (c->mute || depth >= 16) return;
    for (int child : c->layerChildren)
      noteOnChannel(child, offset, pitch, velocity, lengthFrames, isStep, fx, np, sp, hitLen, depth + 1, live);
    return;
  }
  FxNote n;
  n.at = fxClock_ + offset;
  // Steps play C5 at the generator's step velocity (sampler 1, synth FL's
  // default 0.78) for one step; notes keep theirs.
  n.step = isStep;
  n.live = live;
  n.pitch = isStep ? Note::kRootPitch : pitch;
  n.vel = isStep ? (c->instrument ? Note{}.velocity : 1.f) : velocity;
  n.len = isStep ? 0 : lengthFrames;
  if (sp && isStep) {  // step properties (Graph Editor); null = the plain step above
    n.pitch = sp->pitch;
    n.vel = c->instrument ? sp->velocity : sp->velocity / StepProps::kDefaultVelocity;
    n.len = hitLen;
    n.pan = sp->pan;
    n.modX = sp->modX;
    n.modY = sp->modY;
    n.release = sp->release;
    n.finePitch = sp->finePitch;
  }
  if (np && !isStep) {
    n.pan = np->pan;
    n.modX = np->modX;
    n.modY = np->modY;
    n.release = np->release;
    n.finePitch = np->finePitch;
    n.porta = np->porta && !np->slide;
    n.slide = np->slide;
    n.color = std::clamp(static_cast<int>(np->color), 0, Note::kColors - 1);
  }
  if (fx && !n.slide && c->misc.noteFxActive())  // slide notes are never arpeggiated / echoed
    if (NoteFx* f = noteFxSlot(ch, true)) {
      const double fps = framesPerStep(eventFpb(offset));
      if (live && !live_->addRoute(ch, live, fps, c->misc.shift, c->misc.echoTime, c->misc.echoCount)) return;
      f->input(c->misc, n, fps, fxSongBase_ + offset);
      return;
    }
  if (live && !live_->addRoute(ch, live)) return;
  emitNote(*c, offset, n);
}

void Engine::emitNote(const Channel& c, int offset, const FxNote& n) {
  const int at = offset - srcPos_;  // for the generators: from where they render next
  // Tracking: key relative to C5 (+-48 semitones = +-1), velocity -1..1
  // around 0.5; velocity -> volume 1 (default) is the plain velocity gain.
  const ChannelMisc& m = c.misc;
  const float kx = std::clamp(static_cast<float>(n.pitch - Note::kRootPitch) / 48.f, -1.f, 1.f);
  const float vs = n.vel * 2.f - 1.f;
  const float vt = m.velTrack[ChannelMisc::kVol];
  const float gain = vt == 1.f ? n.vel : std::max(0.f, 1.f + (n.vel - 1.f) * vt);
  const float kv = m.keyTrack[ChannelMisc::kVol];
  const float volMul = kv == 0.f ? 1.f : std::max(0.f, 1.f + kv * kx);
  const float panOff = n.pan + m.keyTrack[ChannelMisc::kPan] * kx + m.velTrack[ChannelMisc::kPan] * vs;
  // Porta / slide pitch memory (semitones, fine included) per color group.
  const double semis = n.finePitch != 0.f ? n.pitch + static_cast<double>(n.finePitch) : static_cast<double>(n.pitch);
  LastPitch* lp = lastPitchOf(c.id);
  const uint16_t bit = static_cast<uint16_t>(1u << n.color);
  const bool hasPrev = (lp->has & bit) != 0;
  const double prev = lp->semis[static_cast<size_t>(n.color)];
  if (!n.live) {  // sequenced porta notes glide from sequenced notes, as when exported
    lp->has = static_cast<uint16_t>(lp->has | bit);
    lp->semis[static_cast<size_t>(n.color)] = semis;
  }
  if (n.slide) {
    const int64_t frames = std::max<int64_t>(1, n.len);
    if (c.instrument) {
      c.instrument->slide(at, semis, n.color, frames);
    } else {
      const SamplerParams& sp = c.sampler;
      const double rate = std::exp2((semis - sp.rootNote) / 12.0 + static_cast<double>(sp.fineCents) / 1200.0);
      sampler_.slide(c.id, n.color, at, rate, frames);
    }
    return;
  }
  const bool defaults = n.release == 0.5f && n.modY == 0.f && n.finePitch == 0.f && !n.porta && n.color == 0 && !n.live;
  if (c.instrument) {
    // Steps and the channel preview play for one step; previews without a
    // length get a 0.5 s note.
    const double fps = framesPerStep(eventFpb(offset));
    int64_t len = n.len;
    if (len <= 0) len = n.step && offset >= 0 && fps > 0 ? static_cast<int64_t>(fps) : sampleRate_ / 2;
    const bool plain = c.kind == Channel::kSynth;  // the synth has no Mod X / Mod Y tracking
    if (plain && defaults && n.modX == 0.f) {
      c.instrument->noteOn(at, n.pitch, gain, len, volMul, panOff, nullptr);
      return;
    }
    Instrument::NoteExtra x;
    x.fine = static_cast<double>(n.finePitch);
    x.releaseMul = Note::releaseMul(n.release);
    x.cutoffOff = n.modX;
    x.resOff = n.modY;
    x.color = n.color;
    x.tag = n.live;
    x.porta = n.porta && hasPrev;
    x.portaFrom = prev;
    x.portaFrames = c.instrument->portaFrames();
    if (!plain) {
      x.velocity = n.vel;
      x.cutoffOff += m.keyTrack[ChannelMisc::kModX] * kx + m.velTrack[ChannelMisc::kModX] * vs;
      x.resOff += m.keyTrack[ChannelMisc::kModY] * kx + m.velTrack[ChannelMisc::kModY] * vs;
    }
    if (x.portaFrames <= 0) {
      const double ms = c.sampler.slideMs > 0.f ? static_cast<double>(c.sampler.slideMs) : 50.0;
      x.portaFrames = std::max(1, static_cast<int>(ms * sampleRate_ / 1000.0));
    }
    c.instrument->noteOn(at, n.pitch, gain, len, volMul, panOff, &x);
    return;
  }
  // rate = 2^((note - root) / 12 + fine / 1200); the PITCH knob (or its
  // automation) multiplies it live in the sampler.
  const SamplerParams& sp = c.sampler;
  double rate = std::exp2((n.pitch - sp.rootNote) / 12.0 + static_cast<double>(sp.fineCents) / 1200.0);
  if (n.finePitch != 0.f)
    rate = std::exp2((semis - sp.rootNote) / 12.0 + static_cast<double>(sp.fineCents) / 1200.0);
  const float modX = n.modX + m.keyTrack[ChannelMisc::kModX] * kx + m.velTrack[ChannelMisc::kModX] * vs;
  const float modY = n.modY + m.keyTrack[ChannelMisc::kModY] * kx + m.velTrack[ChannelMisc::kModY] * vs;
  int64_t len = n.len;
  if (n.step && len <= 0) {
    // A step is a one-step note when something needs its note-off (loop, or
    // the INS volume envelope's release); otherwise a one-shot. Rep hits
    // (and gated steps) arrive with their own length and are cut there.
    const double fps = framesPerStep(eventFpb(offset));
    const bool needsOff = sp.loopOn || sp.ins.env[InsParams::kVolume].on;
    len = needsOff && fps > 0 ? std::max<int64_t>(1, static_cast<int64_t>(fps)) : 0;
  }
  Sampler::NoteExtra x;
  x.color = n.color;
  x.tag = n.live;
  x.releaseMul = Note::releaseMul(n.release);
  x.porta = n.porta;
  if (n.porta && hasPrev) {
    x.portaRatio = std::exp2((prev - semis) / 12.0);
    const double ms = sp.slideMs > 0.f ? static_cast<double>(sp.slideMs) : 50.0;
    x.portaFrames = std::max(1, static_cast<int>(ms * sampleRate_ / 1000.0));
  }
  sampler_.trigger(c.id, at, rate, volMul == 1.f ? gain : gain * volMul, len, &sp, panOff, modX, modY,
                   defaults ? nullptr : &x);
}

void Engine::settleNoteFx() {
  for (int i = 0; i < kNoteFxSlots; ++i) {
    NoteFx& f = noteFx_[static_cast<size_t>(i)];
    const int id = f.channel.load(std::memory_order_relaxed);
    if (id == 0) continue;
    const Channel* c = channelIn(patCurrent_, id);
    if (c && c->misc.arpDir <= 0) f.dropHeld();
    if (c && (c->misc.noteFxActive() || !f.idle())) continue;
    f.reset();  // removed / back to defaults: slot freed
    f.channel.store(0, std::memory_order_release);
    for (auto& r : fxNoSlot_) r.store(0, std::memory_order_relaxed);  // a slot is free: refused channels retry
  }
}

void Engine::queueEvent(int ch, int offset, int pitch, float vel, int64_t len, bool step, const Note* note,
                        const StepProps* props, int64_t hitLen) {
  if (nSeqEvents_ >= kMaxSeqEvents) {
    seqFull_ = true;
    return;
  }
  const uint32_t seq = static_cast<uint32_t>(nSeqEvents_);
  seqEvents_[static_cast<size_t>(nSeqEvents_++)] = {offset, seq, ch, pitch, vel, step, len, hitLen, note, props};
}

void Engine::playSegment(int64_t t0, int len, int off, const Pattern* pat, double fpb) {
  fxSongBase_ = t0 - off;
  for (int done = 0; done < len;) {
    int m = len - done;
    for (;; m = std::max(1, m / 2)) {  // more events than the buffer holds: a shorter stretch
      nSeqEvents_ = 0;
      seqFull_ = false;
      if (pat) collectPattern(*pat, t0 + done, m, off + done, fpb);
      else collectPatternClips(t0 + done, m, off + done, fpb);
      if (!seqFull_ || m == 1) break;
    }
    std::sort(seqEvents_.get(), seqEvents_.get() + nSeqEvents_, [](const SeqEvent& a, const SeqEvent& b) {
      return a.offset != b.offset ? a.offset < b.offset : a.seq < b.seq;
    });
    done += m;
    playEvents(off + done, fpb);
  }
}

void Engine::playEvents(int to, double fpb) {
  StepClock sc;
  sc.fps = framesPerStep(fpb);
  sc.map = current_->tempo.get();
  sc.clockToSong = fxSongBase_ - fxClock_;
  sc.sampleRate = sampleRate_;
  const int64_t end = fxClock_ + to;
  for (int next = 0;;) {
    int64_t due = next < nSeqEvents_ ? fxClock_ + seqEvents_[static_cast<size_t>(next)].offset : NoteFx::kNever;
    for (int i = 0; i < kNoteFxSlots; ++i) due = std::min(due, noteFx_[static_cast<size_t>(i)].nextDue());
    if (!exportActive_)
      if (const int64_t l = live_->nextDue(*this); l != LiveNotes::kNever)
        due = std::min(due, fxClock_ + (l - live_->clock()));
    if (due >= end) break;
    const int at = std::max(srcPos_, static_cast<int>(std::max<int64_t>(due - fxClock_, 0)));
    renderSources(at);
    for (; next < nSeqEvents_ && seqEvents_[static_cast<size_t>(next)].offset <= at; ++next) {
      const SeqEvent& e = seqEvents_[static_cast<size_t>(next)];
      noteOnChannel(e.ch, at, e.pitch, e.vel, e.len, e.step, true, e.note, e.props, e.hitLen);
    }
    if (!exportActive_) {  // after the sequencer's notes of the same frame
      liveAt_ = at;
      live_->run(live_->clock() + at, *this);
    }
    const int64_t clock = fxClock_ + at;
    for (int last = 0;;) {  // by channel id: slots are bound in the order the channels first played
      NoteFx* f = nullptr;
      int id = 0;
      for (int i = 0; i < kNoteFxSlots; ++i) {
        NoteFx& x = noteFx_[static_cast<size_t>(i)];
        const int ch = x.channel.load(std::memory_order_relaxed);
        if (ch > last && (!f || ch < id) && x.nextDue() <= clock) {
          f = &x;
          id = ch;
        }
      }
      if (!f) break;
      last = id;
      const Channel* c = channelIn(patCurrent_, id);
      f->process(c->misc, clock, 1, sc, fxDue_.get(), [&](int, const FxNote& note) {
        if (note.vel > NoteFx::kSilentVel) exportEchoAt_ = exportDone_ + at;
        emitNote(*c, at, note);
      });
    }
  }
  nSeqEvents_ = 0;
}

void Engine::renderSources(int to) {
  if (to <= srcPos_) return;
  float* busL[Mixer::kInserts];
  float* busR[Mixer::kInserts];
  for (int i = 0; i < Mixer::kInserts; ++i) {
    busL[i] = srcL_[i] + srcPos_;
    busR[i] = srcR_[i] + srcPos_;
  }
  const int n = to - srcPos_;
  sampler_.setBends(live_->bends(), live_->bendCount());
  srcNeedPrev_ = sampler_.render(*patCurrent_, busL, busR, Mixer::kInserts, n, patPrev_);
  srcNeedPrev_ = renderInstruments(busL, busR, n, localFpb_) || srcNeedPrev_;
  for (int i = 0; i < nChanRamps_; ++i) {
    int& left = sampRamps_[static_cast<size_t>(i)].left;
    chanRamps_[static_cast<size_t>(i)].left = left = std::max(0, left - n);
  }
  srcPos_ = to;
}

void Engine::collectPattern(const Pattern& p, int64_t t0, int len, int off, double fpb) {
  const auto swing = [this](int ch, float sw) { return swingOf(ch, sw); };
  const TempoMap* tmap = current_->tempo.get();
  if (!tmap) {
    forEachOnset(
        p, patCurrent_->swing, fpb, t0, len,
        [&](int ch, int o, const StepProps* sp, int64_t hitLen) {
          queueEvent(ch, off + o, Note::kRootPitch, 0.f, 0, true, nullptr, sp, hitLen);
        },
        swing, patLooped_);
    forEachNoteOnset(p, fpb, t0, len, [&](int ch, int o, int pitch, float vel, int64_t lenFrames, const Note* np) {
      queueEvent(ch, off + o, pitch, vel, lenFrames, false, np, nullptr, 0);
    });
    return;
  }
  // Events at nominal frames (constant project tempo) mapped through the
  // tempo map from pattern tick 0; each lands in the block that holds its
  // real frame, so results do not depend on the block size.
  const Warp w{tmap, fpb};
  const int64_t P = patternFrames(p, fpb), t1 = t0 + len;
  const int64_t n0 = std::max<int64_t>(0, static_cast<int64_t>(std::floor(w.nom(t0))) - 2);
  const int64_t n1 = std::min<int64_t>(P, static_cast<int64_t>(std::ceil(w.nom(t1))) + 2);
  if (n1 <= n0) return;
  forEachOnset(
      p, patCurrent_->swing, fpb, n0, n1 - n0,
      [&](int ch, int o, const StepProps* sp, int64_t hitLen) {
        const int64_t r = w.real(n0 + o);
        if (r < t0 || r >= t1) return;
        const int64_t hl = hitLen > 0 ? std::max<int64_t>(1, w.real(n0 + o + hitLen) - r) : 0;
        queueEvent(ch, off + static_cast<int>(r - t0), Note::kRootPitch, 0.f, 0, true, nullptr, sp, hl);
      },
      swing, patLooped_);
  forEachNoteOnset(p, fpb, n0, n1 - n0, [&](int ch, int o, int pitch, float vel, int64_t lenFrames, const Note* np) {
    const int64_t r = w.real(n0 + o);
    if (r < t0 || r >= t1) return;
    const int64_t lf = std::max<int64_t>(1, w.real(n0 + o + lenFrames) - r);
    queueEvent(ch, off + static_cast<int>(r - t0), pitch, vel, lf, false, np, nullptr, 0);
  });
}

void Engine::collectPatternClips(int64_t t0, int len, int bufOff, double fpb) {
  bool anySolo = false;
  for (const Track& t : current_->tracks) anySolo = anySolo || t.solo;
  for (const Track& t : current_->tracks) {
    if (t.mute || (anySolo && !t.solo)) continue;
    for (const Clip& c : t.clips) {
      if (c.pattern <= 0 || c.mute) continue;
      const Pattern* p = patCurrent_->find(c.pattern);
      if (!p) continue;  // deleted (the timeline snapshot may lag)
      if (const TempoMap* tm = current_->tempo.get()) {
        // Clip laid out in nominal frames (constant project tempo), events
        // mapped back to real frames through the tempo map; offset stays
        // nominal (pattern-local at the project tempo).
        const Warp w{tm, fpb};
        Clip nc = c;
        nc.start = std::llround(w.nom(c.start));
        nc.length = std::max<int64_t>(1, std::llround(w.nom(c.start + c.length)) - nc.start);
        const int64_t t1 = t0 + len;
        const int64_t n0 = static_cast<int64_t>(std::floor(w.nom(t0))) - 2;
        const int64_t n1 = static_cast<int64_t>(std::ceil(w.nom(t1))) + 2;
        const int64_t realEnd = c.start + c.length;
        forEachClipEvent(
            nc, *p, patCurrent_->swing, fpb, n0, n1 - n0,
            [&](int ch, int64_t tf, int pitch, float vel, int64_t lenFrames, bool isStep, const Note* np,
                const StepProps* sp) {
              const int64_t r = std::max(c.start, w.real(tf));
              if (r < t0 || r >= t1 || r >= realEnd) return;
              const int64_t lf = lenFrames > 0 ? std::max<int64_t>(1, std::min(realEnd, w.real(tf + lenFrames)) - r)
                                               : lenFrames;
              queueEvent(ch, bufOff + static_cast<int>(r - t0), pitch, vel, lf, isStep, np, sp,
                         sp && sp->rep > 1 ? lf : 0);
            },
            [this](int ch, float sw) { return swingOf(ch, sw); });
        continue;
      }
      forEachClipEvent(
          c, *p, patCurrent_->swing, fpb, t0, len,
          [&](int ch, int64_t tf, int pitch, float vel, int64_t lenFrames, bool isStep, const Note* np,
              const StepProps* sp) {
            queueEvent(ch, bufOff + static_cast<int>(tf - t0), pitch, vel, lenFrames, isStep, np, sp,
                       sp && sp->rep > 1 ? lenFrames : 0);
          },
          [this](int ch, float sw) { return swingOf(ch, sw); });
    }
  }
}

Engine::ChanAuto* Engine::chanAuto(int ch, bool create) {
  for (int i = 0; i < nChanAuto_; ++i)
    if (chanAuto_[static_cast<size_t>(i)].ch == ch) return &chanAuto_[static_cast<size_t>(i)];
  if (!create || nChanAuto_ >= kMaxAutoChannels) return nullptr;
  ChanAuto& a = chanAuto_[static_cast<size_t>(nChanAuto_++)];
  a = ChanAuto{};
  a.ch = ch;
  return &a;
}

void Engine::resolveChannelMods() {
  int k = 0;
  for (int i = 0; i < nChanAuto_; ++i) {
    ChanAuto a = chanAuto_[static_cast<size_t>(i)];
    const Channel* c = channelIn(patCurrent_, a.ch);
    if (!c) continue;  // channel removed
    if (a.hasVol && c->volume != a.baseVol) a.hasVol = false;  // knob moved by hand
    if (a.hasPan && c->pan != a.basePan) a.hasPan = false;
    if (a.hasPitch) {  // no knob: kept only while some automation targets it
      const AutoTarget pt{kAutoChannelPitch, a.ch, 0, 0};
      const auto& v = current_->automations;
      a.hasPitch = std::any_of(v.begin(), v.end(), [&](const auto& x) { return x->target == pt; });
    }
    // Mod X / Mod Y have no knob override rule: kept while automation targets them.
    const auto targeted = [&](int kind) {
      const AutoTarget pt{kind, a.ch, 0, 0};
      const auto& v = current_->automations;
      return std::any_of(v.begin(), v.end(), [&](const auto& x) { return x->target == pt; });
    };
    if (a.hasModX) a.hasModX = targeted(kAutoChannelModX);
    if (a.hasModY) a.hasModY = targeted(kAutoChannelModY);
    bool anyLvl = false;
    for (int l = 0; l < 4; ++l) {
      if (a.hasLvl[l]) a.hasLvl[l] = targeted(kLevelKinds[l]);
      anyLvl = anyLvl || a.hasLvl[l];
    }
    if (!a.hasVol && !a.hasPan && !a.hasPitch && !a.hasModX && !a.hasModY && !anyLvl) continue;
    chanAuto_[static_cast<size_t>(k)] = a;
    Sampler::ChannelMod& m = mods_[static_cast<size_t>(k)];
    m.channel = a.ch;
    m.volume = a.hasVol ? a.vol : c->volume;
    m.pan = a.hasPan ? a.pan : c->pan;
    // Pitch automation replaces the PITCH knob (pitchCents) while it exists.
    m.rate = a.hasPitch                       ? std::exp2(a.semis / 12.0)
             : c->sampler.pitchCents != 0.f ? std::exp2(static_cast<double>(c->sampler.pitchCents) / 1200.0)
                                            : 1.0;
    m.modX = a.hasModX ? a.modX : -1.f;
    m.modY = a.hasModY ? a.modY : -1.f;
    m.hasLevels = anyLvl;
    m.levelPan = a.hasLvl[0] ? a.lvl[0] : c->misc.levelPan;
    m.levelVol = a.hasLvl[1] ? a.lvl[1] : c->misc.levelVol;
    m.levelModX = a.hasLvl[2] ? a.lvl[2] : c->misc.levelModX;
    m.levelModY = a.hasLvl[3] ? a.lvl[3] : c->misc.levelModY;
    ++k;
  }
  nChanAuto_ = k;
  sampler_.setMods(mods_.data(), k);
  int r = 0;
  for (int i = 0; i < nChanRamps_; ++i) {
    const ChanRamp& x = chanRamps_[static_cast<size_t>(i)];
    const Channel* c = channelIn(patCurrent_, x.ch);
    if (!c || x.left <= 0) continue;
    chanRamps_[static_cast<size_t>(r)] = x;
    float v[4] = {c->volume, c->pan, c->misc.levelVol, c->misc.levelPan};
    if (const ChanAuto* a = chanAuto(x.ch, false)) {
      if (a->hasVol) v[0] = a->vol;
      if (a->hasPan) v[1] = a->pan;
      if (a->hasLvl[1]) v[2] = a->lvl[1];
      if (a->hasLvl[0]) v[3] = a->lvl[0];
    }
    for (int j = 0; j < 4; ++j)
      if (x.on[j]) v[j] = x.from.v[j];
    sampRamps_[static_cast<size_t>(r++)] = {x.ch, x.left, sampleRate_ / 100, v[0] * v[2], v[1] + v[3]};
  }
  nChanRamps_ = r;
  sampler_.setRamps(sampRamps_.data(), r);
}

void Engine::writeTarget(const AutoTarget& t, float v, int frames) {
  switch (t.kind) {
    case kAutoChannelVolume:
    case kAutoChannelPan:
    case kAutoChannelPitch: {
      const Channel* c = channelIn(patCurrent_, t.a);
      ChanAuto* a = c ? chanAuto(t.a, true) : nullptr;
      if (!a) return;
      if (t.kind == kAutoChannelVolume) {
        a->hasVol = true;
        a->vol = v * 1.25f;
        a->baseVol = c->volume;
      } else if (t.kind == kAutoChannelPan) {
        a->hasPan = true;
        a->pan = v * 2.f - 1.f;
        a->basePan = c->pan;
      } else {
        a->hasPitch = true;
        a->semis = (static_cast<double>(v) * 2.0 - 1.0) * 2.0;  // +-200 cents
      }
      break;
    }
    case kAutoChannelModX:
    case kAutoChannelModY: {
      ChanAuto* a = channelIn(patCurrent_, t.a) ? chanAuto(t.a, true) : nullptr;
      if (!a) return;
      const float x = std::clamp(v, 0.f, 1.f);
      if (t.kind == kAutoChannelModX) {
        a->hasModX = true;
        a->modX = x;
      } else {
        a->hasModY = true;
        a->modY = x;
      }
      break;
    }
    case kAutoChannelLevelPan:
    case kAutoChannelLevelVol:
    case kAutoChannelLevelModX:
    case kAutoChannelLevelModY: {
      ChanAuto* a = channelIn(patCurrent_, t.a) ? chanAuto(t.a, true) : nullptr;
      if (!a) return;
      const int i = t.kind - kAutoChannelLevelPan;
      a->hasLvl[i] = true;
      a->lvl[i] = levelOf(i, std::clamp(v, 0.f, 1.f));
      break;
    }
    case kAutoInsertVolume: mixer_.automateVolume(t.a, v * 1.25f, frames); break;
    case kAutoInsertPan: mixer_.automatePan(t.a, v * 2.f - 1.f, frames); break;
    case kAutoSendLevel: mixer_.automateSend(t.a, t.b, v * 1.25f, frames); break;
    case kAutoFxParam: mixer_.automateFxParam(t.a, t.b, t.c, v, frames); break;
    case kAutoSynthParam: {
      const Channel* c = channelIn(patCurrent_, t.a);
      if (c && c->kind == Channel::kSynth) c->instrument->automateParam(t.b, v);
      break;
    }
    case kAutoInstrumentParam: {
      const Channel* c = channelIn(patCurrent_, t.a);
      if (c && c->kind == Channel::kInstrument) c->instrument->automateParam(t.b, v);
      break;
    }
    case kAutoMasterVolume: masterVolume_.automate(std::clamp(v, 0.f, 1.f)); break;
    default: break;
  }
}

const Automation* Engine::clipAutomation(const Clip& c) const {
  if (c.automation <= 0 || c.mute) return nullptr;
  // Automations are kept sorted by id (ids only grow; delete keeps order).
  const auto& autos = current_->automations;
  const auto it =
      std::lower_bound(autos.begin(), autos.end(), c.automation, [](const auto& p, int id) { return p->id < id; });
  return it != autos.end() && (*it)->id == c.automation && !(*it)->points.empty() ? it->get() : nullptr;
}

double Engine::clipTick(const Clip& c, int64_t frame, double fpb) const {
  constexpr double kTicksPerBeat = 96.0;
  const TempoMap* tm = current_->tempo.get();
  return tm ? tm->frameToTick(static_cast<double>(frame)) - tm->frameToTick(static_cast<double>(c.start)) +
                  static_cast<double>(c.offset) / fpb * kTicksPerBeat
            : static_cast<double>(frame - c.start + c.offset) / fpb * kTicksPerBeat;
}

void Engine::writeAutomation(const Automation& a, float v, int frames) {
  writeTarget(a.target, v, frames);
  if (exportActive_) return;  // what is read back stays the live value
  a.state->value.store(v, std::memory_order_release);
  a.state->stamp.store(++autoStamp_, std::memory_order_release);
}

void Engine::landAutomation(int64_t end, int64_t pos, double fpb) {
  int nLanded = 0;
  for (const Track& t : current_->tracks) {  // two ending together: the first track wins
    if (t.mute) continue;
    for (const Clip& c : t.clips) {
      if (c.start + c.length != end) continue;
      const Automation* a = clipAutomation(c);
      if (!a || nLanded >= kMaxAutoTargets) continue;
      const auto playsOn = [&](const Track& u) {
        return !u.mute && std::any_of(u.clips.begin(), u.clips.end(), [&](const Clip& o) {
          if (pos < o.start || pos >= o.start + o.length) return false;
          const Automation* b = clipAutomation(o);
          return b && b->target == a->target;
        });
      };
      const auto landed = appliedTargets_.begin() + nLanded;
      if (std::find(appliedTargets_.begin(), landed, a->target) != landed ||
          std::any_of(current_->tracks.begin(), current_->tracks.end(), playsOn))
        continue;
      appliedTargets_[static_cast<size_t>(nLanded++)] = a->target;
      const double tick = clipTick(c, end, fpb);
      writeAutomation(*a, evalAutomationEnd(*a, tick, tick - clipTick(c, end - 1, fpb)), kAutoTick);
    }
  }
}

Engine::ChanLevels Engine::levelsOf(const Channel& c) {
  ChanLevels l{{c.volume, c.pan, c.misc.levelVol, c.misc.levelPan}};
  if (const ChanAuto* a = chanAuto(c.id, false)) {
    if (a->hasVol && a->baseVol == c.volume) l.v[0] = a->vol;
    if (a->hasPan && a->basePan == c.pan) l.v[1] = a->pan;
    if (a->hasLvl[1]) l.v[2] = a->lvl[1];
    if (a->hasLvl[0]) l.v[3] = a->lvl[0];
  }
  for (int i = 0; i < nChanRamps_; ++i) {
    const ChanRamp& r = chanRamps_[static_cast<size_t>(i)];
    if (r.ch != c.id) continue;
    const float w = static_cast<float>(r.left) / static_cast<float>(sampleRate_ / 100);
    for (int k = 0; k < 4; ++k)
      if (r.on[k]) l.v[k] += (r.from.v[k] - l.v[k]) * w;
  }
  return l;
}

void Engine::noteLevels() {
  nLevelsWere_ = 0;
  const auto add = [&](int ch) {
    const auto end = levelsWere_.begin() + nLevelsWere_;
    const Channel* c = channelIn(patCurrent_, ch);
    if (!c || nLevelsWere_ >= kMaxAutoChannels ||
        std::any_of(levelsWere_.begin(), end, [ch](const ChanRamp& r) { return r.ch == ch; }))
      return;
    ChanRamp& r = levelsWere_[static_cast<size_t>(nLevelsWere_++)];
    r = ChanRamp{};
    r.ch = ch;
    r.from = levelsOf(*c);
  };
  for (int i = 0; i < nChanAuto_; ++i) add(chanAuto_[static_cast<size_t>(i)].ch);
  for (int i = 0; i < nChanRamps_; ++i) add(chanRamps_[static_cast<size_t>(i)].ch);
  if (songMode_)
    for (const auto& a : current_->automations)
      if (std::find(std::begin(kLevelTargets), std::end(kLevelTargets), a->target.kind) != std::end(kLevelTargets))
        add(a->target.a);
  masterWas_ = masterVolume_.get();
  if (masterLeft_ > 0)
    masterWas_ += (masterFrom_ - masterWas_) * static_cast<float>(masterLeft_) / static_cast<float>(sampleRate_ / 100);
}

void Engine::rampLevels(int applied, bool rest) {
  const auto written = [&](const AutoTarget& t) {
    const auto end = appliedTargets_.begin() + applied;
    return std::find(appliedTargets_.begin(), end, t) != end;
  };
  nChanRamps_ = 0;
  for (int i = 0; i < nLevelsWere_; ++i) {
    ChanRamp r = levelsWere_[static_cast<size_t>(i)];
    const ChanLevels now = levelsOf(*channelIn(patCurrent_, r.ch));
    for (int k = 0; k < 4; ++k) {
      r.on[k] = now.v[k] != r.from.v[k] && !written({kLevelTargets[k], r.ch, 0, 0});
      if (r.on[k]) r.left = sampleRate_ / 100;
    }
    if (r.left > 0) levelsWere_[static_cast<size_t>(nChanRamps_++)] = r;
  }
  std::copy_n(levelsWere_.begin(), nChanRamps_, chanRamps_.begin());
  masterFrom_ = masterWas_;
  masterLeft_ = masterVolume_.get() != masterWas_ && !written({kAutoMasterVolume, 0, 0, 0}) && !(rest && mixer_.masterSilent())
                    ? sampleRate_ / 100
                    : 0;
}

void Engine::releaseAutomation(bool rest) {
  nChanAuto_ = 0;
  mixer_.releaseAutomation(rest);
  masterVolume_.release();
  for (const Channel& c : patCurrent_->channels)
    if (c.instrument) c.instrument->releaseAutomation();
}

void Engine::chaseAutomation(int64_t pos, double fpb, int frames) {
  // One pass over the clips, as applyAutomation() makes on every tick.
  auto& last = current_->autoEnds;
  std::fill(last.begin(), last.end(), AutoEnd{});
  for (const Track& t : current_->tracks) {  // two ending together: the first track wins
    if (t.mute) continue;
    for (const Clip& c : t.clips) {
      if (c.start + c.length > pos) continue;
      const Automation* a = clipAutomation(c);
      if (!a) continue;
      AutoEnd& e = last[static_cast<size_t>(a->slot)];
      if (!e.clip || c.start + c.length > e.clip->start + e.clip->length) e = {&c, a};
    }
  }
  for (const AutoEnd& e : last) {
    if (!e.clip) continue;  // none ended yet
    const Clip& c = *e.clip;
    const Automation& a = *e.automation;
    const int64_t end = c.start + c.length;
    const double tick = clipTick(c, end, fpb);
    writeAutomation(a, evalAutomationEnd(a, tick, tick - clipTick(c, end - 1, fpb)), frames);
  }
}

int Engine::applyAutomation(int64_t pos, double fpb, int frames) {
  int nApplied = 0;
  for (const Track& t : current_->tracks) {  // track order: the first track wins an overlap
    if (t.mute) continue;
    for (const Clip& c : t.clips) {
      if (pos < c.start || pos >= c.start + c.length) continue;
      const Automation* a = clipAutomation(c);
      if (!a) continue;
      bool taken = false;
      for (int i = 0; i < nApplied && !taken; ++i) taken = appliedTargets_[static_cast<size_t>(i)] == a->target;
      if (taken) continue;
      // More distinct targets active at once than the dedupe table holds: the
      // rest are skipped this tick (the first, topmost clips keep winning).
      if (nApplied >= kMaxAutoTargets) continue;
      appliedTargets_[static_cast<size_t>(nApplied++)] = a->target;
      writeAutomation(*a, evalAutomation(*a, clipTick(c, pos, fpb)), frames);
    }
  }
  return nApplied;
}

int Engine::automationTick(int n, double fpb) {
  const int64_t reached = transport_.position();
  int64_t pos = reached;
  // The transport wraps lazily (on the next advance): evaluate where it plays.
  if (transport_.isPlaying() && transport_.loopEnabled() && pos >= transport_.loopEnd()) pos = transport_.loopStart();
  // The song starts at, or jumps to, a place it did not play up to; or it is
  // left for the patterns. An export has its own way in (exportBegin).
  // Automation edited while stopped counts as one; while playing it does not.
  const bool playing = transport_.isPlaying(), rest = !autoWasPlaying_;
  if (!exportActive_) {
    if (autoHold_ && live_->startsBefore(live_->clock() + n)) autoHold_ = false;
    if (songMode_ && current_->autoRev != autoRev_ && !(playing && autoWasPlaying_)) autoAt_ = kAutoElsewhere;
    autoRev_ = current_->autoRev;
    autoWasPlaying_ = playing;
  }
  const bool held = autoHold_ && !playing;
  const bool jumped = !exportActive_ && (songMode_ ? pos != autoAt_ && !held : autoAt_ != kAutoReleased);
  const uint64_t before = autoStamp_;
  if (jumped) {
    noteLevels();
    releaseAutomation(rest);
  }
  int applied = 0;
  if (songMode_ && !current_->automations.empty()) {
    if (transport_.isPlaying() && exportEvents_) {
      int64_t m = kAutoTick - pos % kAutoTick;
      if (transport_.loopEnabled() && pos < transport_.loopEnd()) m = std::min(m, transport_.loopEnd() - pos);
      n = static_cast<int>(std::min<int64_t>(n, m));
      // A clip's end cuts the block, on or off the grid: its target lands on
      // the end value there; the other targets wait for their next tick.
      for (const Track& t : current_->tracks)
        for (const Clip& c : t.clips)
          if (const int64_t left = c.start + c.length - pos; left > 0 && left < n && clipAutomation(c))
            n = static_cast<int>(left);
      const int ramp = autoJump_ ? 1 : static_cast<int>(m);
      if (jumped) chaseAutomation(pos, fpb, ramp);
      else if (reached == autoNextPos_) landAutomation(reached, pos, fpb);  // played up to here, not a seek
      // A caller block that ends between ticks continues the same tick: no
      // extra evaluation, so results do not depend on the block size.
      const bool continuing = !jumped && pos == autoNextPos_ && current_ == autoLastSnap_ && pos % kAutoTick != 0;
      // The first evaluation of a fresh engine or of an export jumps to the
      // value (1-frame ramp), so an export never depends on what played
      // before; everything else (ticks, seek, loop wrap) ramps over one tick.
      if (!continuing) applied = applyAutomation(pos, fpb, ramp);
      autoJump_ = false;
      autoNextPos_ = pos + n;
    } else if (held && !exportActive_) {
      autoNextPos_ = -1;  // nothing is written: see autoHold_
    } else if (jumped || pos != autoLastPos_ || current_ != autoLastSnap_) {
      if (jumped) chaseAutomation(pos, fpb, kAutoTick);
      // Seek / edit while stopped. An export's tail holds the values of the
      // range's end (exportRender), wherever the stopped transport stands.
      if (!exportActive_) applied = applyAutomation(pos, fpb, kAutoTick);
      autoNextPos_ = -1;
    }
    if (!held || exportActive_) {
      autoLastPos_ = pos;
      autoLastSnap_ = current_;
    }
  }
  if (jumped) {
    rampLevels(applied, rest);
    for (const auto& a : current_->automations)  // what was not written has no value here
      if (a->state->stamp.load(std::memory_order_relaxed) <= before) a->state->value.store(-1.f, std::memory_order_release);
  }
  if (!exportActive_) {
    if (!songMode_) autoAt_ = kAutoReleased;
    else if (held && pos != autoAt_) autoAt_ = kAutoElsewhere;
    else autoAt_ = transport_.isPlaying() ? pos + n : pos;
  }
  resolveChannelMods();
  return n;
}

Instrument::RenderContext Engine::contextOf(const Channel& c, double fpb) const {
  Instrument::RenderContext rc;
  rc.insert = c.insert;
  rc.volume = c.volume;
  rc.pan = c.pan;
  rc.framesPerBeat = fpb;
  rc.playing = transport_.isPlaying();
  rc.ins = &c.sampler.ins;
  rc.levelModX = c.misc.levelModX;
  rc.levelModY = c.misc.levelModY;
  rc.panLaw = current_->panLaw;
  return rc;
}

bool Engine::renderInstruments(float* const* busL, float* const* busR, int n, double fpb) {
  bool anySolo = false;
  for (const Channel& c : patCurrent_->channels) anySolo = anySolo || c.solo || c.soloEff;
  LoadMeter* const load = load_.detail();
  for (const Channel& c : patCurrent_->channels)
    if (c.instrument) {
      const ChannelTimer timer(load, c.id);
      float vol = c.volume, pan = c.pan;
      double semis = c.kind == Channel::kInstrument ? static_cast<double>(c.sampler.pitchCents) / 100.0 : 0.0;
      if (const ChanAuto* a = chanAuto(c.id, false)) {  // resolved this block
        if (a->hasVol) vol = a->vol;
        if (a->hasPan) pan = a->pan;
        if (a->hasPitch) semis = a->semis;
      }
      // Misc levels (or their automation): x volume, + pan.
      float lvlVol = c.misc.levelVol, lvlPan = c.misc.levelPan;
      Instrument::RenderContext rc = contextOf(c, fpb);
      if (const ChanAuto* a = chanAuto(c.id, false)) {
        if (a->hasLvl[0]) lvlPan = a->lvl[0];
        if (a->hasLvl[1]) lvlVol = a->lvl[1];
        if (a->hasLvl[2]) rc.levelModX = a->lvl[2];
        if (a->hasLvl[3]) rc.levelModY = a->lvl[3];
        if (a->hasModX) rc.modX = a->modX;
        if (a->hasModY) rc.modY = a->modY;
      }
      if (lvlVol != 1.f) vol *= lvlVol;
      if (lvlPan != 0.f) pan = std::clamp(pan + lvlPan, -1.f, 1.f);
      c.instrument->setPitchOffset(live_->bendCount() ? semis + live_->bendSemis(c.id) : semis);
      rc.volume = vol;
      rc.pan = pan;
      for (int i = 0; i < nChanRamps_; ++i) {
        const Sampler::Ramp& r = sampRamps_[static_cast<size_t>(i)];
        if (r.channel != c.id) continue;
        rc.rampLeft = r.left;
        rc.rampTotal = r.total;
        rc.rampVolume = r.volume;
        rc.rampPan = std::clamp(r.pan, -1.f, 1.f);
      }
      rc.audible = !c.mute && !(anySolo && !c.solo && !c.soloEff);
      c.instrument->render(busL, busR, Mixer::kInserts, n, rc);
    }
  bool needPrev = false;
  if (patPrev_)  // removed channels: fade out from the replaced snapshot
    for (const Channel& c : patPrev_->channels) {
      if (!c.instrument || channelIn(patCurrent_, c.id)) continue;
      c.instrument->fadeOutAll();
      needPrev = c.instrument->render(busL, busR, Mixer::kInserts, n, contextOf(c, fpb)) || needPrev;
    }
  return needPrev;
}

void Engine::adoptSnapshots() {
  // Swap snapshots first so commands (e.g. Preview) see the latest channels.
  // Swap only once the old snapshot is retired; if the retire queue is full,
  // keep the popped snapshot waiting and retry next block (no leak, no free here).
  for (;;) {
    if (!waiting_ && !publishQ_.pop(waiting_)) break;
    if (!retireQ_.push(current_)) break;
    if (waiting_->tempo != current_->tempo) heldBpm_ = 0.0;
    current_ = waiting_;
    waiting_ = nullptr;
  }
  for (;;) {
    if (!patWaiting_ && !patPublishQ_.pop(patWaiting_)) break;
    if (patPrev_) {
      if (!patRetireQ_.push(patPrev_)) break;
      patPrev_ = nullptr;
    }
    patPrev_ = patCurrent_;  // retired once its removed voices have faded
    patCurrent_ = patWaiting_;
    patWaiting_ = nullptr;
  }
  for (;;) {
    if (!prevWaiting_ && !prevPublishQ_.pop(prevWaiting_)) break;
    if (prevCur_ && !prevRetireQ_.push(prevCur_)) break;
    prevCur_ = prevWaiting_;
    prevWaiting_ = nullptr;
    prevPos_ = 0.0;
    prevEnded_ = !prevCur_->buf;
    if (prevEnded_) prevPosOut_.store(-1, std::memory_order_release);
  }
}

void Engine::renderPreview(float* L, float* R, int n) {
  if (prevEnded_ && prevCur_ && prevRetireQ_.push(prevCur_)) prevCur_ = nullptr;  // stop voice / retry
  if (prevEnded_ || !prevCur_ || !prevCur_->buf) return;
  const AudioBuffer& b = *prevCur_->buf;
  const int64_t frames = prevCur_->to - prevCur_->from;
  const double len = static_cast<double>(frames);
  const float* l = b.data[0].data() + prevCur_->from;
  const float* r = (b.data.size() > 1 ? b.data[1].data() : b.data[0].data()) + prevCur_->from;
  double pos = prevPos_;
  for (int i = 0; i < n; ++i) {
    if (pos >= len) {
      if (!prevCur_->loop) {
        prevEnded_ = true;
        break;
      }
      pos = std::fmod(pos, len);
    }
    const int64_t k = static_cast<int64_t>(pos);
    const float f = static_cast<float>(pos - static_cast<double>(k));
    int64_t k1 = k + 1;
    if (k1 >= frames) k1 = prevCur_->loop ? 0 : k;
    L[i] += l[k] + (l[k1] - l[k]) * f;
    R[i] += r[k] + (r[k1] - r[k]) * f;
    pos += prevCur_->step;
  }
  if (pos >= len) {
    if (prevCur_->loop) pos = std::fmod(pos, len);
    else prevEnded_ = true;
  }
  prevPos_ = pos;
  prevPosOut_.store(prevEnded_ ? -1 : prevCur_->from + static_cast<int64_t>(pos), std::memory_order_release);
  // An ended voice goes back to the control thread now (its copy is freed there).
  if (prevEnded_ && prevRetireQ_.push(prevCur_)) prevCur_ = nullptr;
}

void Engine::applyCommands() {
  Command cmd;
  const bool wasPlaying = transport_.isPlaying();
  while (cmdQ_.pop(cmd)) {
    switch (cmd.type) {
      case CmdType::Play:
        autoHold_ = false;
        // Previews while stopped must not feed porta memory: the first porta
        // note after Play has no previous note.
        if (!transport_.isPlaying())
          for (LastPitch& l : lastPitch_) l = LastPitch{};
        if (!startRecordOnPlay()) transport_.play();
        break;
      case CmdType::Stop:
        if (Recorder* r = recLive_.load(std::memory_order_acquire)) {
          if (r->phase == Recorder::kCountIn || r->phase == Recorder::kArmed) r->cancel();
          else if (r->phase == Recorder::kRecording) r->end();
          inputs_.setCountDrops(false);
        }
        live_->dropAll(*this);
        if (transport_.isPlaying()) autoHold_ = true;
        {
          const int64_t at = transport_.position();
          transport_.stop();
          if (cmd.enabled) transport_.setPosition(at);  // a pause
        }
        resetNoteFx();  // pending echoes/arp notes never sound after stop
        sampler_.releaseAll();
        for (const Channel& c : patCurrent_->channels)
          if (c.instrument) c.instrument->releaseAll();
        break;
      case CmdType::Bpm:
        transport_.setBpm(cmd.bpm);
        heldBpm_ = 0.0;
        break;
      case CmdType::Loop: transport_.setLoop(cmd.s, cmd.e, cmd.enabled); break;
      case CmdType::Seek:
        transport_.setPosition(cmd.s);
        resetNoteFx(true);
        if (!wasPlaying) autoHold_ = false;  // else it belongs to the Stop
        break;
      case CmdType::SongMode: songMode_ = cmd.enabled; break;
      case CmdType::Preview: noteOnChannel(static_cast<int>(cmd.s), 0, Note::kRootPitch, 0.f, 0, true, false); break;
      case CmdType::PreviewNote:
        noteOnChannel(static_cast<int>(cmd.s), 0, static_cast<int>(cmd.e), static_cast<float>(cmd.bpm), 0, false,
                      false);
        break;
      case CmdType::PreviewPad:
        autoHold_ = false;
        if (const Channel* c = channelIn(patCurrent_, static_cast<int>(cmd.s)); c && c->instrument)
          c->instrument->padOn(static_cast<int>(cmd.e), static_cast<float>(cmd.bpm));
        break;
    }
  }
}

int Engine::renderBlock(float* out, int n) {
  if (!exportActive_) {  // an export renders the project as it was when it began
    liveAt_ = 0;
    live_->take(*this);  // before the snapshots: a channel added just before its first key is known
    adoptSnapshots();
    applyCommands();
    live_->sweep(*this);
  }

  const double fpb = transport_.framesPerBeat();
  const TempoMap* tmap = current_->tempo.get();
  // No map: pending NoteFx follow a tempo change. With a map every event takes
  // the tempo at its own tick when it is scheduled (eventFpb), so nothing is
  // rescaled per block (block-size independent).
  if (!tmap) {
    if (fxFpb_ > 0.0 && fpb > 0.0 && fpb != fxFpb_)
      for (int i = 0; i < kNoteFxSlots; ++i) noteFx_[static_cast<size_t>(i)].rescale(fxClock_, fpb / fxFpb_);
    fxFpb_ = fpb;
  } else {
    fxFpb_ = 0.0;
  }
  if (!exportActive_) {
    endCountIn();  // before the block is cut on the song's tempo and automation grids
    if (const Recorder* r = recLive_.load(std::memory_order_acquire); r && r->phase == Recorder::kCountIn) {
      n = static_cast<int>(std::min<int64_t>(n, r->countLeft));  // the song starts on the beat after the last click
      const int64_t start = transport_.position();
      SongTrace::Piece p;
      p.clock = live_->clock();
      p.length = n;
      p.frame = start - r->countLeft;
      p.fpb = r->countFpb;
      p.tick = (tmap ? tmap->frameToTick(static_cast<double>(start)) : static_cast<double>(start) * TempoMap::kPpq / fpb) -
               static_cast<double>(r->countLeft) * TempoMap::kPpq / r->countFpb;
      p.state = LiveStamp::kLeadIn;
      p.pattern = songMode_ ? 0 : patCurrent_->current;
      live_->trace(p, recNotes_.load(std::memory_order_relaxed), *this);
    }
  }
  n = tempoTick(n, fpb);
  mixer_.drainFx();  // effects set this block exist before automation writes them
  const int uncut = n;
  n = automationTick(n, fpb);
  if (tempoNextPos_ >= 0) tempoNextPos_ -= uncut - n;  // the tempo read stays valid up to where the block is cut
  const Pattern* curPat = patCurrent_->find(patCurrent_->current);
  transport_.setPatternLoop(!songMode_, patLoopFrames(curPat, fpb));

  // Sources add into the mixer buses; the metronome (scratch) joins Master
  // after the solo gate so soloing an insert keeps the click.
  mixer_.clear(n);
  for (int i = 0; i < Mixer::kInserts; ++i) {
    srcL_[i] = mixer_.busL(i);
    srcR_[i] = mixer_.busR(i);
  }
  settleNoteFx();
  float* L = scratchL_.data();
  float* R = scratchR_.data();
  std::memset(L, 0, sizeof(float) * static_cast<size_t>(n));
  std::memset(R, 0, sizeof(float) * static_cast<size_t>(n));
  if (!exportActive_) renderInputs(n, L, R);  // live input never reaches an export
  sampler_.setClock(localFpb_, transport_.isPlaying());
  sampler_.setPanLaw(current_->panLaw);
  if (!exportActive_) renderPreview(L, R, n);      // audio editor preview, Master at unity
  const bool click = !exportActive_ && metronome_on_.load(std::memory_order_acquire);  // never exported
  // advance() covers at most 2 segments per call; a pattern shorter than half
  // a block needs several calls to fill it.
  int covered = 0;
  while (exportEvents_ && covered < n) {
    Transport::Segment segs[2] = {};
    const int count = transport_.advance(n - covered, segs);
    if (count == 0) break;
    int got = 0;
    for (int i = 0; i < count; ++i) {
      const auto& sg = segs[i];
      const int off = covered + sg.bufferOffset;
      if (!exportActive_) traceSong(sg.timelineFrame, off, sg.length, LiveStamp::kPlaying, fpb);
      if (songMode_) {
        float* tl[Mixer::kInserts];
        float* tr[Mixer::kInserts];
        for (int b = 0; b < Mixer::kInserts; ++b) {
          tl[b] = srcL_[b] + off;
          tr[b] = srcR_[b] + off;
        }
        renderTimeline(*current_, sg.timelineFrame, sg.length, tl, tr, Mixer::kInserts);
        playSegment(sg.timelineFrame, sg.length, off, nullptr, fpb);
      } else if (curPat) {
        if (sg.timelineFrame == 0 && patRendered_) patLooped_ = true;
        patRendered_ = true;
        playSegment(sg.timelineFrame, sg.length, off, curPat, fpb);
      }
      if (click) {
        const TempoMap* tm = tmap;
        if (!tm && !current_->sigs) {
          metronome_.render(sg.timelineFrame, sg.length, fpb, L + off, R + off);
        } else {
          const TempoMap constant(sampleRate_, transport_.bpm());  // no points: no allocation
          metronome_.render(sg.timelineFrame, sg.length, tm ? *tm : constant,
                            current_->sigs ? *current_->sigs : fourFour_, L + off, R + off);
        }
      }
      got += sg.length;
    }
    covered += got;
    if (got == 0) break;
  }
  if (const Recorder* r = recLive_.load(std::memory_order_acquire);
      !exportActive_ && covered < n && !(r && r->phase == Recorder::kCountIn))
    traceSong(transport_.position(), covered, n - covered, LiveStamp::kStopped, fpb);
  playEvents(n, fpb);  // not playing (or an export's tail): the NoteFx ring out
  renderSources(n);
  srcPos_ = 0;
  fxClock_ += n;
  if (!exportActive_) live_->advance(n);
  if (!srcNeedPrev_ && patPrev_ && patRetireQ_.push(patPrev_))
    patPrev_ = nullptr;

  float pl = 0.f, pr = 0.f;
  mixer_.rampMaster(masterFrom_, masterLeft_, sampleRate_ / 100);
  masterLeft_ = std::max(0, masterLeft_ - n);
  mixer_.process(n, masterVolume_.get(), L, R, out, &pl, &pr);
  if (!exportActive_) filePreview_.render(out, n, masterVolume_.get() * mixer_.masterLevel());  // after Master
  if (!exportActive_) {  // the device is silent during an export: meters too
    atomicMax(peakL_, pl);
    atomicMax(peakR_, pr);
  }
  position_.store(transport_.position(), std::memory_order_release);
  return n;
}

}  // namespace musian

namespace musian {

int Engine::exportStart(const std::string& pathUtf8, int format, int channels, int range, int tail, bool split) {
  if (pathUtf8.empty() || format < 0 || format > 2 || (channels != 1 && channels != 2) || range < 0 ||
      range > 1 || tail < 0 || tail > 1)
    return -1;
  std::lock_guard lk(exportMu_);
  if (export_ && export_->state() == ExportJob::kRunning) return -2;
  const std::filesystem::path p(std::u8string(pathUtf8.begin(), pathUtf8.end()));
  std::error_code ec;
  const auto dir = p.has_parent_path() ? p.parent_path() : std::filesystem::current_path(ec);
  if (ec || !std::filesystem::is_directory(osPath(dir), ec) || std::filesystem::is_directory(osPath(p), ec)) return -3;
  export_.reset();  // joins a finished worker
  ExportJob::Options o;
  o.path = p;
  o.format = static_cast<WavWriter::Format>(format);
  o.channels = channels;
  o.range = range;
  o.cutTail = tail == 1;
  o.split = split;
  ExportJob::Host& host = *this;
  export_ = std::make_unique<ExportJob>(host, std::move(o));
  export_->start();
  return 0;
}

float Engine::exportProgress() {
  std::lock_guard lk(exportMu_);
  return export_ ? export_->progress() : 0.f;
}

int Engine::exportState() {
  std::lock_guard lk(exportMu_);
  return export_ ? export_->state() : ExportJob::kIdle;
}

int Engine::exportCancel() {
  std::lock_guard lk(exportMu_);
  if (!export_ || export_->state() != ExportJob::kRunning) return -1;
  export_->cancel();
  return 0;
}

std::string Engine::exportFiles() {
  std::lock_guard lk(exportMu_);
  std::string s;
  if (!export_) return s;
  for (const auto& f : export_->files()) {
    if (!s.empty()) s += '\n';
    s += f;
  }
  return s;
}

size_t Engine::exportPeakBufferBytes() {
  std::lock_guard lk(exportMu_);
  return export_ ? export_->peakBufferBytes() : 0;
}

int Engine::setInsertName(int i, const std::string& nameUtf8) {
  if (i < 1 || i >= Mixer::kInserts) return -1;
  std::lock_guard lk(mu_);
  insertNames_[static_cast<size_t>(i)] = nameUtf8;
  return 0;
}

std::string Engine::exportInsertName(int insert) {
  std::lock_guard lk(mu_);
  return insertNames_[static_cast<size_t>(insert)];
}

void Engine::hardResetVoices() {
  sampler_.stopAll();
  resetNoteFx();
  for (const Channel& c : patCurrent_->channels)
    if (c.instrument) c.instrument->resetVoices();
  if (patPrev_)
    for (const Channel& c : patPrev_->channels)
      if (c.instrument) c.instrument->resetVoices();
  mixer_.resetTails();
}

void Engine::exportPrepare(int range, const std::atomic<bool>& cancel) {
  // Asked again each round: an edit made meanwhile may need another stretch.
  while (!cancel.load(std::memory_order_acquire)) {
    std::vector<StretchCache::Use> uses;
    {
      std::lock_guard lk(mu_);
      uses = stretchUsesLocked(range == 0);
    }
    if (!stretch_.pending(uses)) return;
    stretch_.waitProgress(20);
  }
}

int64_t Engine::exportBegin(int range) {
  filePreview_.fadeOut();  // while the device still renders
  exportOwns_.store(true, std::memory_order_seq_cst);
  while (audioBusy_.load(std::memory_order_seq_cst)) std::this_thread::yield();
  // Sole renderer from here: settle the queues so the saved state is current.
  // Without a device they may hold more than one round (the latest edits wait
  // outside a full queue).
  for (bool settled = false; !settled;) {
    {
      std::lock_guard lk(mu_);
      flushLocked();
      settled = !pending_ && !patPending_ && pendingCmds_.empty();
    }
    adoptSnapshots();
    applyCommands();
    settled = settled && !waiting_ && !patWaiting_;
  }
  live_->discardAll(*this);  // keys held now are let go; an export has none
  saved_.position = transport_.position();
  saved_.playing = transport_.isPlaying();
  saved_.songMode = songMode_;
  saved_.loop = transport_.loopEnabled();
  saved_.autoLastPos = autoLastPos_;
  saved_.autoNextPos = autoNextPos_;
  saved_.autoSettled = autoLastSnap_ == current_;
  exportActive_ = true;
  filePreview_.drop();
  mixer_.setMetersEnabled(false);
  load_.pause();
  exportEvents_ = true;
  transport_.stop();
  setRenderTempoAt(0);  // synced effects reset to the tempo they start in
  // From here on the render only depends on the project, never on what played
  // before: values automated live return to their knobs, every ramp starts
  // settled and free-running state (LFOs, clocks) starts over.
  {
    std::lock_guard lk(mu_);  // knobs are written under it
    mixer_.beginExport();
    masterVolume_.beginExport();
    for (const Channel& c : patCurrent_->channels)
      if (c.instrument) c.instrument->beginExport();
  }
  std::copy_n(chanAuto_.begin(), nChanAuto_, liveChanAuto_.begin());
  nLiveChanAuto_ = nChanAuto_;
  nChanAuto_ = nChanRamps_ = masterLeft_ = 0;
  hardResetVoices();
  for (int i = 0; i < kNoteFxSlots; ++i) noteFx_[static_cast<size_t>(i)].channel.store(0, std::memory_order_release);
  fxClock_ = 0;
  fxFpb_ = 0.0;
  autoJump_ = true;  // fx were just reset: the first automation value lands at once
  transport_.setLoopEnabled(false);
  songMode_ = range == 0;
  int64_t frames = 0;
  if (songMode_) {
    for (const Track& t : current_->tracks)
      for (const Clip& c : t.clips) frames = std::max(frames, c.start + c.length);
  } else {
    frames = patLoopFrames(patCurrent_->find(patCurrent_->current), transport_.framesPerBeat());
  }
  transport_.setPosition(0);
  transport_.play();
  return frames;
}

void Engine::exportRender(int n, bool events, float* masterL, float* masterR, const float** insL,
                          const float** insR) {
  const ScopedFlushDenormals ftz;
  if (!events && exportEvents_) {  // tail: sources ring out, nothing new starts
    if (songMode_) landAutomation(transport_.position(), transport_.position(), transport_.framesPerBeat());
    transport_.stop();
  }
  exportEvents_ = events;
  live_->discardInput();
  // Automation may split the block at control ticks: gather the pieces.
  float* out = exportOut_.data();
  exportEchoAt_ = -1;
  for (int done = 0; done < n;) {
    exportDone_ = done;
    const int m = renderBlock(out, n - done);
    for (int f = 0; f < m; ++f) {
      masterL[done + f] = out[2 * f];
      masterR[done + f] = out[2 * f + 1];
    }
    for (int i = 1; i < Mixer::kInserts; ++i) {
      float* dst = exportIns_.data() + static_cast<size_t>(i - 1) * 2 * kMaxBlock;
      std::memcpy(dst + done, mixer_.busL(i), sizeof(float) * static_cast<size_t>(m));
      std::memcpy(dst + kMaxBlock + done, mixer_.busR(i), sizeof(float) * static_cast<size_t>(m));
    }
    done += m;
  }
  for (int i = 1; i < Mixer::kInserts; ++i) {
    const float* src = exportIns_.data() + static_cast<size_t>(i - 1) * 2 * kMaxBlock;
    insL[i - 1] = src;
    insR[i - 1] = src + kMaxBlock;
  }
}

bool Engine::channelHeard(const Channel& c, bool anySolo, const std::array<bool, Mixer::kInserts>& audible) {
  if (c.mute || (anySolo && !c.solo && !c.soloEff)) return false;
  const ChanAuto* a = chanAuto(c.id, false);
  const float vol = a && a->hasVol ? a->vol : c.volume, lvl = a && a->hasLvl[1] ? a->lvl[1] : c.misc.levelVol;
  if (!(vol * lvl > Mixer::kClosed)) return false;
  const int insert = std::clamp(c.insert, 0, Mixer::kInserts - 1);
  return c.instrument ? c.instrument->reaches(audible.data(), Mixer::kInserts, insert)
                      : audible[static_cast<size_t>(insert)];
}

ExportJob::Host::Tail Engine::exportTail() {
  if (masterVolume_.get() <= Mixer::kClosed) return Tail{};  // nothing can be heard any more
  Tail t{mixer_.echoDue(), exportEchoAt_};
  bool anySolo = false;
  for (const Channel& c : patCurrent_->channels) anySolo = anySolo || c.solo || c.soloEff;
  const auto audible = mixer_.audibleInserts();
  for (const Channel& c : patCurrent_->channels) {
    if (!channelHeard(c, anySolo, audible)) continue;
    const NoteFx* f = noteFxSlot(c.id, false);
    if ((f && f->audiblePending()) || sampler_.playing(c.id) || (c.instrument && c.instrument->rising())) {
      t.silence = kHold;
      break;
    }
  }
  return t;
}

void Engine::exportEnd() {
  transport_.stop();
  setRenderTempoAt(saved_.position);
  {
    std::lock_guard lk(mu_);
    mixer_.endExport();
    masterVolume_.endExport();
  }
  for (const Channel& c : patCurrent_->channels)
    if (c.instrument) c.instrument->endExport();
  std::copy_n(liveChanAuto_.begin(), nLiveChanAuto_, chanAuto_.begin());
  nChanAuto_ = nLiveChanAuto_;
  hardResetVoices();
  songMode_ = saved_.songMode;
  transport_.setLoopEnabled(saved_.loop);
  transport_.setPosition(saved_.position);
  if (saved_.playing) transport_.play();
  // The automation goes on from where it was: a knob moved by hand since its
  // last evaluation is not written over. An edit it has not seen still counts.
  autoLastPos_ = saved_.autoLastPos;
  autoNextPos_ = saved_.autoNextPos;
  autoLastSnap_ = saved_.autoSettled ? current_ : nullptr;
  position_.store(transport_.position(), std::memory_order_release);
  exportActive_ = false;
  filePreview_.drop();  // one asked for as the export began
  live_->discardAll(*this);
  inputs_.resync();  // input piled up while the export owned the renderer
  mixer_.setMetersEnabled(true);
  exportEvents_ = true;
  exportOwns_.store(false, std::memory_order_seq_cst);
}

}  // namespace musian

namespace musian {

namespace {
std::filesystem::path pathFromUtf8(const std::string& s) { return std::filesystem::path(std::u8string(s.begin(), s.end())); }
std::string pathToUtf8(const std::filesystem::path& p) {
  const auto u = p.u8string();
  return std::string(u.begin(), u.end());
}
}  // namespace

void Engine::quiesce() {
  while (audioBusy_.load(std::memory_order_seq_cst)) std::this_thread::yield();
}

void Engine::setCaptureBackend(std::unique_ptr<CaptureBackend> b) {
  std::lock_guard lk(mu_);
  inputs_.setBackend(std::move(b), [this] { quiesce(); });
  deviceList_.clear();
}

std::vector<InputDeviceInfo> Engine::inputDevices() {
  std::lock_guard lk(mu_);
  return inputs_.devices();
}

int Engine::inputDeviceCount() {
  std::lock_guard lk(mu_);
  deviceList_ = inputs_.devices();
  return static_cast<int>(deviceList_.size());
}

int Engine::inputDeviceInfo(int index, InputDeviceInfo* out) {
  std::lock_guard lk(mu_);
  if (!out || index < 0 || index >= static_cast<int>(deviceList_.size())) return -1;
  *out = deviceList_[static_cast<size_t>(index)];
  return 0;
}

int Engine::insertSetInput(int insert, const std::string* id, int mode) {
  std::lock_guard lk(mu_);
  return inputs_.setInput(insert, id, mode, [this] { quiesce(); });
}

int Engine::insertArm(int insert, bool armed) { return inputs_.setArmed(insert, armed); }
int Engine::insertMonitor(int insert, bool on) { return inputs_.setMonitor(insert, on); }

int Engine::recordSet(bool on, bool countIn) {
  countIn_.store(countIn, std::memory_order_release);
  recOn_.store(on, std::memory_order_release);
  return 0;
}

int Engine::recordState() {
  std::lock_guard rl(recMu_);
  reapRecorderLocked();
  return recState_.load(std::memory_order_acquire);
}

std::string Engine::recordTakes(size_t clearIfFits) {
  std::lock_guard rl(recMu_);
  reapRecorderLocked();
  std::string s = lastTakes_;
  if (clearIfFits > s.size()) lastTakes_.clear();
  return s;
}

int64_t Engine::recordDropped() { return recDropped_.load(std::memory_order_acquire) + inputs_.drops(); }

int Engine::setLatencyCompMs(int ms) {
  if (ms < -200 || ms > 200) return -1;
  compMs_.store(ms, std::memory_order_release);
  return 0;
}

void Engine::discardRecording() {
  std::lock_guard rl(recMu_);
  reapRecorderLocked();
  lastTakes_.clear();
  recDiscard_ = recorder_ != nullptr;
}

int Engine::setRecordFolder(const std::string& utf8) {
  std::lock_guard rl(recMu_);
  recFolder_ = utf8;
  return 0;
}

int Engine::recordCheckFolder() {
  std::string folder;
  std::filesystem::path own;
  {
    std::lock_guard rl(recMu_);
    folder = recFolder_;
    own = spareRecordFolder();
  }
  if (!folder.empty()) return recordFolderTrouble(pathFromUtf8(folder));
  std::error_code ec;  // the default one is made whole: look where it begins
  while (!std::filesystem::exists(osPath(own), ec) && own.has_relative_path()) own = own.parent_path();
  return recordFolderTrouble(own);
}

void Engine::pauseRecordWriterForTest(bool p) {
  std::lock_guard rl(recMu_);
  recPaused_ = p;
  if (recorder_) recorder_->setPaused(p);
}

size_t Engine::recordRingFillForTest() {
  std::lock_guard rl(recMu_);
  return recorder_ ? recorder_->ringFill() : 0;
}

size_t Engine::recordPeakBufferBytesForTest() {
  std::lock_guard rl(recMu_);
  reapRecorderLocked();
  return recorder_ ? recorder_->peakBufferBytes() : lastPeak_;
}

void Engine::reapRecorderLocked() {
  if (!recorder_ || !recorder_->done()) return;
  recLive_.store(nullptr, std::memory_order_seq_cst);
  quiesce();  // no render still holds the pointer
  recorder_->join();
  lastPeak_ = recorder_->peakBufferBytes();
  const int st = recState_.load(std::memory_order_acquire);
  const bool discard = recDiscard_;
  recDiscard_ = false;
  if (!discard && (st == Recorder::kFinished || st == Recorder::kError)) {  // on error: the takes that did finish
    std::string& s = lastTakes_;  // queued until read (a new pass never wipes them)
    for (const auto& t : recorder_->takes()) {
      if (!t.ok) continue;
      if (!s.empty()) s += '\n';
      s += std::to_string(t.insert) + "|" + pathToUtf8(t.path) + "|" + std::to_string(t.start) + "|" +
           std::to_string(t.offset) + "|" + std::to_string(t.channels);
    }
  }
  recorder_.reset();
}

void Engine::prepareRecorderLocked() {
  // The writer thread makes the folder and names the files.
  RecordPlaces places;
  places.folder = recFolder_.empty() ? spareRecordFolder() : pathFromUtf8(recFolder_);
  if (!recFolder_.empty()) places.spare = spareRecordFolder();
  std::vector<Recorder::Take> takes;
  std::array<std::string, Mixer::kInserts> names;
  {
    std::lock_guard lk(mu_);
    names = insertNames_;
    for (int i = 1; i < Mixer::kInserts; ++i) {
      if (!inputs_.armed(i) || !inputs_.healthy(i)) continue;  // a lost input would give an empty take
      Recorder::Take t;
      t.insert = i;
      t.channels = inputs_.recordChannels(i);
      t.baseOffset = inputs_.latencyFrames(i);
      takes.push_back(std::move(t));
    }
  }
  if (!recAudio_.load(std::memory_order_acquire)) takes.clear();
  if (takes.empty() && !recNotes_.load(std::memory_order_acquire)) return;
  const int64_t comp = std::llround(static_cast<double>(compMs_.load(std::memory_order_acquire)) * sampleRate_ / 1000.0);
  for (auto& t : takes) {
    t.baseOffset += comp;  // and the output that plays when it begins: beginRecording()
    t.name = ExportJob::sanitizeName(names[static_cast<size_t>(t.insert)]);
    if (t.name.empty()) t.name = "Insert " + std::to_string(t.insert);
  }
  recTroubleBefore_.store(recTrouble_.load(std::memory_order_acquire) | (recordDropped() > 0 ? kLostAudio : 0),
                          std::memory_order_release);
  recDropped_.store(0, std::memory_order_release);
  inputs_.resetDrops();
  recState_.store(Recorder::kIdle, std::memory_order_release);
  recorder_ = std::make_unique<Recorder>(sampleRate_, kMaxBlock, std::move(takes), recState_, recDropped_, recPaused_,
                                         std::move(places), &recTrouble_);
  recLive_.store(recorder_.get(), std::memory_order_release);
}

bool Engine::startRecordOnPlay() {
  Recorder* r = recLive_.load(std::memory_order_acquire);
  if (!r || r->phase != Recorder::kArmed || !recOn_.load(std::memory_order_acquire)) return false;
  if (countIn_.load(std::memory_order_acquire)) {
    r->phase = Recorder::kCountIn;
    // One bar of the signature, at the tempo, that the take starts in.
    const int64_t pos = transport_.position();
    r->countFpb = tempoFpbAt(pos);
    r->countNum = r->countDen = 4;
    if (current_->sigs) {
      // Same probe as TempoMap::bpmAtStart: a bar's rounded frame may fall just before its tick.
      const double f = static_cast<double>(pos + kTempoProbeFrames);
      const double t = current_->tempo ? current_->tempo->frameToTick(f) : f / r->countFpb * TempoMap::kPpq;
      const TimeSigMap& sigs = *current_->sigs;
      const TimeSigMap::Sig& s = sigs.segment(sigs.segmentAt(static_cast<int64_t>(std::floor(t))));
      r->countNum = s.num;
      r->countDen = s.den;
    }
    r->countLeft = std::llround(4.0 * r->countNum / r->countDen * r->countFpb);
    r->countPos = 0;
    recState_.store(Recorder::kCountInState, std::memory_order_release);
    return true;
  }
  transport_.play();
  beginRecording(*r);
  return true;
}

void Engine::beginRecording(Recorder& r) {
  std::array<size_t, Recorder::kMaxTakes> fill{};
  for (int k = 0; k < r.takeCount(); ++k)
    fill[static_cast<size_t>(k)] =
        inputs_.startFill(r.takeInsert(k)) + static_cast<size_t>(rendered_) + static_cast<size_t>(live_->latency());
  inputs_.resync();  // the first recorded block is at most the target old
  r.begin(transport_.position(), fill.data());
  inputs_.setCountDrops(r.takeCount() > 0);  // no audio taken: a stalled input loses nothing
}

void Engine::endCountIn() {
  Recorder* r = recLive_.load(std::memory_order_acquire);
  if (!r || r->phase != Recorder::kCountIn || r->countLeft > 0) return;
  transport_.play();
  beginRecording(*r);
}

void Engine::renderInputs(int n, float* clickL, float* clickR) {
  Recorder* r = recLive_.load(std::memory_order_acquire);
  inputs_.pull(n);
  if (r && r->phase == Recorder::kCountIn) {  // click forced on, never recorded
    const double quarter = current_->tempo ? r->countFpb : transport_.framesPerBeat();
    metronome_.render(r->countPos, n, quarter * 4.0 / r->countDen, clickL, clickR, r->countNum);
    r->countPos += n;
    r->countLeft -= n;
  }
  for (int i = 1; i < Mixer::kInserts; ++i) {  // monitoring: pre-fx, into the insert bus
    if (!inputs_.armed(i) || !inputs_.monitor(i)) continue;
    const float* l = nullptr;
    const float* rr = nullptr;
    if (!inputs_.signal(i, &l, &rr)) continue;
    float* bl = mixer_.busL(i);
    float* br = mixer_.busR(i);
    for (int f = 0; f < n; ++f) {
      bl[f] += l[f];
      br[f] += rr[f];
    }
  }
  if (r && r->phase == Recorder::kRecording) {
    bool lost = !recOn_.load(std::memory_order_acquire);
    const float* tl[Recorder::kMaxTakes];
    const float* tr[Recorder::kMaxTakes];
    for (int k = 0; k < r->takeCount() && !lost; ++k) {
      const int ins = r->takeInsert(k);
      lost = inputs_.failed(ins) || !inputs_.signal(ins, &tl[k], &tr[k]);
    }
    if (lost) {  // record off, input removed or unplugged: the take ends here
      r->end();
      inputs_.setCountDrops(false);
    } else {
      r->push(n, tl, tr);
    }
  }
}

}  // namespace musian

namespace musian {

void Engine::editFlushLocked() {
  PreviewVoice* v = nullptr;
  while (prevRetireQ_.pop(v)) {
    delete v;
    prevLive_.fetch_sub(1);
  }
  if (prevPending_ && prevPublishQ_.push(prevPending_)) prevPending_ = nullptr;
}

int64_t Engine::editPreviewPos() {
  {
    std::unique_lock lk(editMu_, std::try_to_lock);  // polled by the UI: free retired copies
    if (lk.owns_lock()) editFlushLocked();
  }
  return prevPosOut_.load(std::memory_order_acquire);
}

bool Engine::editPreviewSharesForTest(int h) {
  std::lock_guard lk(editMu_);
  auto it = edits_.find(h);
  if (it == edits_.end()) return false;
  return it->second->shared().use_count() > 2;  // buffer + this copy + a voice
}

size_t Engine::editPreviewHeldForTest() { return static_cast<size_t>(prevLive_.load()); }

void Engine::publishPreviewLocked(PreviewVoice* v) {
  editFlushLocked();
  if (prevPending_) {  // latest wins
    delete prevPending_;
    prevLive_.fetch_sub(1);
  }
  prevLive_.fetch_add(1);
  prevPending_ = v;
  prevPosOut_.store(v->buf ? v->from : -1, std::memory_order_release);
  if (prevPublishQ_.push(prevPending_)) prevPending_ = nullptr;
}

int Engine::editOpen(const std::string& pathUtf8) {
  auto b = std::make_unique<EditBuffer>();
  const int r = b->open(pathUtf8);  // decode outside the lock
  if (r != 0) return r;
  std::lock_guard lk(editMu_);
  editFlushLocked();
  const int h = nextEditId_++;
  edits_[h] = std::move(b);
  return h;
}

int Engine::editClose(int h) {
  std::unique_ptr<EditBuffer> dead;
  {
    std::lock_guard lk(editMu_);
    editFlushLocked();
    auto it = edits_.find(h);
    if (it == edits_.end()) return -1;
    dead = std::move(it->second);
    edits_.erase(it);
  }
  return 0;  // freed here, outside the lock
}

#define MUSIAN_EDIT_FIND(h, onMissing)  \
  std::lock_guard lk(editMu_);          \
  editFlushLocked();                    \
  auto it = edits_.find(h);             \
  if (it == edits_.end()) return onMissing; \
  EditBuffer& b = *it->second

int64_t Engine::editLength(int h) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.length();
}

int Engine::editInfo(int h, int* rate, int* channels) {
  MUSIAN_EDIT_FIND(h, -1);
  if (rate) *rate = b.rate();
  if (channels) *channels = b.channels();
  return 0;
}

int Engine::editPeaks(int h, int64_t from, int64_t to, float* out, int bins) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.peaks(from, to, out, bins);
}

int Engine::editApply(int h, int op, int64_t from, int64_t to, float param) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.apply(op, from, to, param);
}

int Engine::editUndo(int h) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.undo();
}

int Engine::editRedo(int h) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.redo();
}

int Engine::editCanUndo(int h) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.canUndo() ? 1 : 0;
}

int Engine::editCanRedo(int h) {
  MUSIAN_EDIT_FIND(h, -1);
  return b.canRedo() ? 1 : 0;
}

int Engine::editSave(int h, const std::string& pathUtf8) {
  if (pathUtf8.empty()) return -1;
  MUSIAN_EDIT_FIND(h, -1);
  return b.save(std::filesystem::path(std::u8string(pathUtf8.begin(), pathUtf8.end())));
}

size_t Engine::editUndoDepthForTest(int h) {
  MUSIAN_EDIT_FIND(h, 0);
  return b.undoDepth();
}

#undef MUSIAN_EDIT_FIND

size_t Engine::editOpenCountForTest() {
  std::lock_guard lk(editMu_);
  return edits_.size();
}

int Engine::editPreview(int h, int64_t from, int64_t to, bool loop) {
  auto* v = new PreviewVoice;
  std::unique_ptr<PreviewVoice> guard(v);
  {
    std::lock_guard lk(editMu_);
    editFlushLocked();
    auto it = edits_.find(h);
    if (it == edits_.end()) return -1;
    const EditBuffer& b = *it->second;
    if (from < 0 || to > b.length() || from >= to) return -1;
    v->buf = b.shared();  // no copy; the next edit clones if this voice still holds it
    v->from = from;
    v->to = to;
    v->loop = loop;
    v->step = static_cast<double>(b.rate()) / static_cast<double>(sampleRate_);
  }
  stop();  // the song transport stops while previewing
  std::lock_guard lk(editMu_);
  publishPreviewLocked(guard.release());
  return 0;
}

int Engine::editPreviewStop() {
  auto* v = new PreviewVoice;
  std::lock_guard lk(editMu_);
  publishPreviewLocked(v);
  return 0;
}

int Engine::previewFile(const std::string& pathUtf8, float gain) {
  if (exportState() == ExportJob::kRunning) return -2;
  return filePreview_.play(pathUtf8, gain);
}

int Engine::previewFileStop() {
  filePreview_.stop();
  return 0;
}

int Engine::previewFileGain(float gain) { return filePreview_.setGain(gain); }

double Engine::previewFilePos() { return filePreview_.pos(); }

}  // namespace musian

// ---------------------------------------------------------------- live notes, MIDI input

namespace musian {

bool Engine::liveChannel(int ch) const { return channelIn(patCurrent_, ch) != nullptr; }

void Engine::liveStart(int ch, int pitch, float velocity, uint32_t tag) {
  noteOnChannel(ch, liveAt_, pitch, velocity, kOpenLength, false, true, nullptr, nullptr, 0, 0, tag);
}

void Engine::liveStop(int ch, uint32_t tag) {
  const Channel* c = channelIn(patCurrent_, ch);
  if (c && c->instrument) c->instrument->noteOff(tag);
  else sampler_.noteOff(ch, tag);
}

void Engine::liveNoteEnded(int ch, uint32_t note, int64_t frames) {
  if (NoteFx* f = noteFxSlot(ch, false)) f->endLive(note, frames);
}

void Engine::liveSilence() {
  for (int i = 0; i < kNoteFxSlots; ++i) noteFx_[static_cast<size_t>(i)].dropLive();
}

double Engine::liveTick(int64_t frame) const {
  const TempoMap* m = current_->tempo.get();
  return m ? m->frameToTick(static_cast<double>(frame))
           : static_cast<double>(frame) * TempoMap::kPpq / transport_.framesPerBeat();
}

void Engine::traceSong(int64_t frame, int off, int len, int state, double fpb) {
  SongTrace::Piece p;
  p.clock = live_->clock() + off;
  p.length = len;
  p.frame = frame;
  p.mapped = current_->tempo != nullptr;
  if (!p.mapped) {  // with a map: read by trace() where it needs them
    p.fpb = fpb;
    p.tick = liveTick(frame);
  }
  p.state = state;
  p.pattern = songMode_ ? 0 : patCurrent_->current;
  live_->trace(p, recNotes_.load(std::memory_order_relaxed), *this);
}

int Engine::liveNoteOn(int ch, int pitch, float velocity) {
  if (pitch < 0 || pitch > 127 || !(velocity >= 0.f && velocity <= 1.f)) return -1;
  {
    std::lock_guard lk(mu_);
    flushLocked();
    if (!findChannel(ch)) return kUnknownTrack;
  }
  LiveEvent e;
  e.kind = LiveEvent::kOn;
  e.channel = ch;
  e.pitch = pitch;
  e.vel = velocity;
  e.timeNs = liveNow_();
  return live_->send(0, e) ? 0 : -2;
}

int Engine::liveNoteOff(int ch, int pitch) {
  if (pitch < 0 || pitch > 127) return -1;
  LiveEvent e;
  e.kind = LiveEvent::kOff;
  e.channel = ch;
  e.pitch = pitch;
  e.timeNs = liveNow_();
  live_->send(0, e);  // dropped: the engine lets go of every key of the app
  return 0;
}

int Engine::livePanic() {
  LiveEvent e;
  e.kind = LiveEvent::kPanic;
  e.timeNs = liveNow_();
  live_->send(0, e);
  return 0;
}

int Engine::recordSetNotes(bool on) {
  recNotes_.store(on, std::memory_order_release);
  return 0;
}

int Engine::recordSetAudio(bool on) {
  recAudio_.store(on, std::memory_order_release);
  return 0;
}

void Engine::closeMidiLocked(int slot) {
  MidiInput& in = midiIn_[static_cast<size_t>(slot)];
  if (!in.source) return;
  in.source->close();  // its thread pushes nothing more: this one may
  in.source.reset();
  LiveEvent e;
  e.kind = LiveEvent::kGone;
  e.handle = in.handle;
  e.timeNs = liveNow_();
  live_->send(slot + 1, e);
  in.handle = 0;
  in.device = {};
}

void Engine::reapMidiLocked() {
  for (int i = 0; i < kMidiInputs; ++i)
    if (const auto& s = midiIn_[static_cast<size_t>(i)].source; s && !s->healthy()) closeMidiLocked(i);
}

void Engine::setMidiBackend(std::unique_ptr<MidiInBackend> b) {
  std::lock_guard sk(midiScanMu_);
  std::lock_guard lk(midiMu_);
  for (int i = 0; i < kMidiInputs; ++i) closeMidiLocked(i);
  midiList_.clear();
  midiBackend_ = std::move(b);
}

int Engine::midiInCount() {
  std::lock_guard sk(midiScanMu_);
  auto list = midiBackend_ ? midiBackend_->devices() : std::vector<MidiInInfo>{};
  std::lock_guard lk(midiMu_);
  midiList_ = std::move(list);
  reapMidiLocked();
  return static_cast<int>(midiList_.size());
}

int Engine::midiInRescan() {
  if (!midiScanning_.load(std::memory_order_acquire)) {
    if (midiScanner_.joinable()) midiScanner_.join();
    midiScanning_.store(true, std::memory_order_release);
    try {
      midiScanner_ = std::thread([this] {
        try {
          midiInCount();
        } catch (...) {  // out of memory: the next one tries again
        }
        midiScans_.fetch_add(1, std::memory_order_acq_rel);
        midiScanning_.store(false, std::memory_order_release);
      });
    } catch (...) {
      midiScanning_.store(false, std::memory_order_release);
      throw;
    }
  }
  return midiInScans();
}

int Engine::midiInListed() {
  std::lock_guard lk(midiMu_);
  return static_cast<int>(midiList_.size());
}

bool Engine::isOn(const MidiInput& in, const MidiInInfo& d) {
  if (!in.source || !in.source->healthy()) return false;
  return in.device.port.empty() || d.port.empty() ? in.device.id == d.id
                                                    : in.device.port == d.port && in.device.name == d.name;
}

int Engine::midiInInfo(int index, MidiInInfo* out, int* handle) {
  std::lock_guard lk(midiMu_);
  if (index < 0 || index >= static_cast<int>(midiList_.size())) return -1;
  *out = midiList_[static_cast<size_t>(index)];
  *handle = 0;
  for (const MidiInput& in : midiIn_)
    if (isOn(in, *out)) *handle = in.handle;
  return 0;
}

int Engine::midiInOpen(const std::string& id) {
  std::lock_guard sk(midiScanMu_);
  if (!midiBackend_) return MidiInBackend::kFailed;
  const auto list = midiBackend_->devices();  // who has this id now
  const auto device = std::find_if(list.begin(), list.end(), [&](const MidiInInfo& d) { return d.id == id; });
  std::lock_guard lk(midiMu_);
  reapMidiLocked();
  if (device == list.end()) return MidiInBackend::kMissing;
  int slot = -1;
  for (int i = kMidiInputs - 1; i >= 0; --i) {
    const MidiInput& in = midiIn_[static_cast<size_t>(i)];
    if (isOn(in, *device)) return in.handle;
    if (!in.source) slot = i;
  }
  if (slot < 0) return -5;
  const int handle = nextMidiHandle_++;
  live_->configure(slot + 1, 1, 2.f);
  int err = MidiInBackend::kFailed;
  auto src = midiBackend_->open(
      *device,
      [live = live_.get(), slot, handle](uint8_t status, uint8_t d1, uint8_t d2, int64_t ns) {
        const int kind = status & 0xF0;
        if (kind == 0xA0 || kind == 0xC0 || kind == 0xF0) return;  // not used
        LiveEvent e;
        e.status = status;
        e.d1 = d1 & 0x7F;
        e.d2 = d2 & 0x7F;
        e.handle = handle;
        e.timeNs = ns;
        live->send(slot + 1, e);
      },
      &err);
  if (!src) return err;
  midiIn_[static_cast<size_t>(slot)] = {handle, *device, std::move(src)};
  return handle;
}

int Engine::midiInClose(int handle) {
  std::lock_guard lk(midiMu_);
  for (int i = 0; i < kMidiInputs; ++i)
    if (handle > 0 && midiIn_[static_cast<size_t>(i)].handle == handle) {
      closeMidiLocked(i);
      return 0;
    }
  return -1;
}

int Engine::midiInState(int handle) {
  std::lock_guard lk(midiMu_);
  reapMidiLocked();
  for (const MidiInput& in : midiIn_)
    if (handle > 0 && in.handle == handle) return 1;
  return 0;
}

int Engine::midiInConfig(int handle, int curve, float bendSemis) {
  if (curve < 0 || curve > 2 || !(bendSemis >= 0.f && bendSemis <= 24.f)) return -1;
  std::lock_guard lk(midiMu_);
  for (int i = 0; i < kMidiInputs; ++i)
    if (handle > 0 && midiIn_[static_cast<size_t>(i)].handle == handle) {
      live_->configure(i + 1, curve, bendSemis);
      return 0;
    }
  return -1;
}

int Engine::midiSetTarget(int ch) {
  if (ch < 0) return -1;
  if (ch > 0) {
    std::lock_guard lk(mu_);
    if (!findChannel(ch)) return kUnknownTrack;
  }
  live_->setTarget(ch);
  return 0;
}

int Engine::midiPoll(LiveStamp* out, int cap) {
  if (std::unique_lock lk(midiMu_, std::try_to_lock); lk) reapMidiLocked();  // else a scan is at it
  int n = 0;
  while (n < cap && live_->poll(out[n])) ++n;
  return n;
}

}  // namespace musian
