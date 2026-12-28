// Engine: choosing, losing and recovering the output device.
//
// wish_ is what the user chose, active_ what is open. They differ while a
// substitute plays: the wish is missing or refused, and pollOutput() goes back
// to it. Only one device renders at a time: each open device holds a number,
// and the callbacks of any other than liveOutput_ give silence.
//
// While any output can play, one does. Which one is tried next is decided by
// nextOutput() (core/output_choice.h).
#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <utility>

#include "engine.h"

namespace musian {

namespace {
int64_t steadyNs() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
}  // namespace

AudioDevice* Engine::outputQueryLocked() {
  if (!outputQuery_ && factory_) outputQuery_ = factory_();
  return outputQuery_.get();
}

std::string Engine::outputTargetLocked(const OutputConfig& c) {
  if (!c.id.empty()) return c.id;
  AudioDevice* q = outputQueryLocked();
  return q ? q->defaultId() : std::string();
}

void Engine::closeOutputLocked() {
  if (device_) {
    device_->close();  // no callbacks after close() returns
    device_.reset();
  }
  deviceRunning_.store(false, std::memory_order_release);
}

// No device renders now: act as the renderer for a moment (an export may start meanwhile).
void Engine::beforeOutputRendersLocked() {
  audioBusy_.store(true, std::memory_order_seq_cst);
  if (!exportOwns_.load(std::memory_order_seq_cst)) filePreview_.dropStopped();
  audioBusy_.store(false, std::memory_order_release);
}

// Stop ends a pass at the next render, and with no output left there is none:
// this one takes its place, heard by nobody.
void Engine::endPassWithoutOutputLocked() {
  if (device_ || !outputWanted_ || !recorder_ || !recorder_->finishing()) return;
  flushLocked();
  std::array<float, 2 * 64> out;
  renderGuarded(out.data(), 64, false);
}

// Healthy as far as it knows, but it has not called back for half a second, or
// for four of its blocks (at most a second).
bool Engine::outputStalledLocked() const {
  const int64_t blocks = int64_t{4} * device_->blockFrames() * 1000 / sampleRate_;
  return steadyNs() - outputBeat_.load(std::memory_order_acquire) > std::clamp<int64_t>(blocks, 500, 1000) * 1000000;
}

// A pass begins and ends in a render. An output that is dead or stalled gives
// none, so it is replaced here and now, not at the next poll. Closing it first
// waits for a callback that is still running: should it come back to life, it
// renders before what follows, never beside it.
void Engine::passNeedsOutput() {
  std::lock_guard lk(mu_);
  if (!outputWanted_) return;
  if (device_ && (!device_->healthy() || outputStalledLocked())) {
    recoverOutputLocked();
    outputMended_ = true;
  }
  endPassWithoutOutputLocked();
}

// Opens `c` as device_. With a healthy device_ playing, the new one is silent
// until the old one is closed; on failure the old one plays on untouched.
int Engine::openOutputLocked(const OutputConfig& c) {
  auto dev = factory_ ? factory_() : nullptr;
  if (!dev) return OutputError::kMissing;
  const bool handover = device_ != nullptr;
  const int n = ++outputSerial_;
  if (!handover) {
    beforeOutputRendersLocked();
    live_->requestDiscard();  // keys held or played while nothing rendered are stale
    liveOutput_.store(n, std::memory_order_seq_cst);
    deviceRunning_.store(true, std::memory_order_release);  // before callbacks start
  }
  const int r = dev->openWith(c, sampleRate_, [this, n, d = dev.get()](float* out, int frames) {
    if (liveOutput_.load(std::memory_order_seq_cst) == n) {
      live_->setLatency(d->bufferFrames());  // known before the first callback
      outputBeat_.store(steadyNs(), std::memory_order_release);
      renderGuarded(out, frames, true);
      outputFrames_.fetch_add(frames, std::memory_order_relaxed);
    } else if (out && frames > 0) {
      std::memset(out, 0, sizeof(float) * static_cast<size_t>(frames) * 2);
    }
  });
  if (r != 0) {
    if (!handover) deviceRunning_.store(false, std::memory_order_release);
    return r;
  }
  if (handover) {
    device_->close();
    beforeOutputRendersLocked();
    liveOutput_.store(n, std::memory_order_seq_cst);
  }
  outputBeat_.store(steadyNs(), std::memory_order_release);
  outputFrames_.store(0, std::memory_order_relaxed);  // the prefill does not count: a dead stream has it too
  device_ = std::move(dev);
  active_ = c;
  inputs_.resync(device_->blockFrames());  // drop input captured while no device was rendering
  return 0;
}

// From a healthy device to `c`, whose endpoint is `target`. On failure the old
// one still plays, or device_ is null: the caller recovers.
int Engine::switchOutputLocked(const OutputConfig& c, const std::string& target) {
  if (target.empty() || target != device_->deviceId()) return openOutputLocked(c);
  // One endpoint cannot be open twice in different modes. What can be refused
  // beforehand is, without a gap in the sound.
  OutputCaps caps;
  if (AudioDevice* q = outputQueryLocked())
    if (const int r = q->caps(c.id, c.mode, sampleRate_, &caps); r && r != OutputError::kInUse) return r;  // in use: by us
  closeOutputLocked();
  return openOutputLocked(c);
}

// Notices what was plugged, unplugged or changed: old trouble is forgotten.
// Asking Windows takes some ms: without `wait` it is the answer to the poll before.
void Engine::lookAtOutputsLocked(bool wait) {
  AudioDevice* q = outputQueryLocked();
  if (!q) return;
  std::optional<OutputsNow> told = wait ? q->outputsNow() : q->outputsLately();
  if (!told || *told == outputsNow_) return;  // not told: no news
  OutputsNow now = std::move(*told);
  for (const auto& [id, format] : now.formats) {
    const auto old = outputsNow_.formats.find(id);
    if (old == outputsNow_.formats.end() || old->second != format) outputFresh_.insert(id);
  }
  outputsNow_ = std::move(now);
  outputTrouble_.clear();
}

OutputScene Engine::outputSceneLocked() const {
  OutputScene s;
  s.wish = wish_;
  s.now = outputsNow_;
  s.trouble = outputTrouble_;
  s.fresh = outputFresh_;
  if (device_) s.playing = OutputKey{device_->deviceId(), active_.mode, active_.bufferFrames};
  return s;
}

// No (healthy) device: the best that opens now.
void Engine::recoverOutputLocked() {
  const OutputsNow before = outputsNow_;
  lookAtOutputsLocked(true);
  std::optional<OutputKey> revive;
  if (device_) {
    const OutputKey key{device_->deviceId(), active_.mode, active_.bufferFrames};
    const int64_t frames = outputFrames_.load(std::memory_order_relaxed);
    if (frames >= outputSteadyFrames()) {
      outputTrouble_.erase(key);
    } else if (before == outputsNow_ && outputPresent(outputsNow_, key.endpoint)) {  // else unplugged or changed
      OutputTrouble& t = outputTrouble_[key];
      t.stalled = t.stalled || frames == 0;
      t.wait = outputWait(t.deaths++);
      t.age = 0;
      if (t.deaths == 1 && !t.stalled) revive = key;
    }
    closeOutputLocked();
  }
  OutputScene s = outputSceneLocked();
  s.revive = revive;
  const OutputKey wish = outputLadder(wish_, outputsNow_.def).front().key;
  bool refused = false;
  outputReason_ = outputPresent(outputsNow_, wish.endpoint) ? OutputError::kFailed : OutputError::kMissing;
  while (const auto next = nextOutput(s)) {
    const int r = openOutputLocked(next->config);
    if (next->key == wish) {
      outputReason_ = r;
      refused = r != 0;
    }
    if (r == 0) break;
    s.tried.insert(next->key);
  }
  outputFresh_.clear();
  if (device_ && refused) {  // just tried: not again at the next poll
    OutputTrouble& t = outputTrouble_[wish];
    t.wait = outputWait(++t.refusals);
    t.age = 0;
  }
}

// A healthy device plays: goes to something better than it, if there is.
int Engine::improveOutputLocked() {
  OutputScene s = outputSceneLocked();
  const OutputKey wish = outputLadder(wish_, outputsNow_.def).front().key;
  if (s.playing == wish) outputReason_ = 0;
  else if (!outputPresent(outputsNow_, wish.endpoint)) outputReason_ = OutputError::kMissing;
  int changed = 0;
  while (const auto next = nextOutput(s)) {
    const int r = switchOutputLocked(next->config, next->key.endpoint);
    if (next->key == wish) outputReason_ = r;
    if (r == 0) {
      changed = 1;
      break;
    }
    OutputTrouble& t = outputTrouble_[next->key];
    t.wait = outputWait(++t.refusals);
    t.age = 0;
    if (!device_) {
      recoverOutputLocked();
      changed = 1;
      break;
    }
    s.tried.insert(next->key);
  }
  outputFresh_.clear();
  return changed;
}

int Engine::startDevice() {
  std::lock_guard lk(mu_);
  flushLocked();
  outputWanted_ = true;
  if (device_ && device_->healthy()) return 0;
  outputTrouble_.clear();
  recoverOutputLocked();
  if (device_) return 0;
  return outputQueryLocked() ? -2 : -1;
}

void Engine::stopDevice() {
  std::lock_guard lk(mu_);
  outputWanted_ = false;
  outputReason_ = 0;
  closeOutputLocked();
}

bool Engine::deviceHealthy() {
  std::lock_guard lk(mu_);
  return device_ && device_->healthy();
}

int Engine::setOutput(const OutputConfig& c) {
  const int mode = static_cast<int>(c.mode);
  if (mode < 0 || mode > 2 || c.bufferFrames < 0) return OutputError::kBadArgs;
  std::lock_guard rl(recMu_);
  // The take is aligned with the latency it started with. A dead device never
  // ends a pass, so it must not hold the choice back. A pass that is ending
  // still counts: the caller tries again, this never waits for it.
  reapRecorderLocked();
  if (recorder_ && deviceHealthy()) {
    std::lock_guard lk(mu_);
    return c == wish_ && !outputReason_ ? 0 : OutputError::kRecording;
  }
  std::lock_guard lk(mu_);
  if (!outputWanted_) {  // nothing to try it on: startDevice() will
    wish_ = c;
    return 0;
  }
  if (device_ && device_->healthy()) {
    // Already so, maybe under another name (the default device by its id).
    if (c == active_ || (c.mode == active_.mode && c.bufferFrames == active_.bufferFrames &&
                         !device_->deviceId().empty() && outputTargetLocked(c) == device_->deviceId())) {
      active_ = c;
    } else if (const int r = switchOutputLocked(c, outputTargetLocked(c))) {
      if (!device_) recoverOutputLocked();
      return r;
    }
  } else {
    closeOutputLocked();
    if (const int r = openOutputLocked(c)) {
      recoverOutputLocked();
      return r;
    }
  }
  wish_ = c;
  outputReason_ = 0;
  outputTrouble_.clear();  // the user asked for it: everything gets its chance again
  return 0;
}

int Engine::pollOutput() {
  std::lock_guard rl(recMu_);
  bool mended = false;
  {
    std::lock_guard lk(mu_);
    if (!outputWanted_) return 0;
    mended = std::exchange(outputMended_, false);
    for (auto& [key, t] : outputTrouble_) ++t.age;
    if (!device_ || !device_->healthy()) {
      const bool had = device_ != nullptr;
      recoverOutputLocked();
      endPassWithoutOutputLocked();
      return had || device_ || mended ? 1 : 0;
    }
    if (outputFrames_.load(std::memory_order_relaxed) >= outputSteadyFrames())
      outputTrouble_.erase({device_->deviceId(), active_.mode, active_.bufferFrames});
    lookAtOutputsLocked(false);
  }
  reapRecorderLocked();
  if (recorder_) return mended;  // after the take
  std::lock_guard lk(mu_);
  return improveOutputLocked() || mended;
}

OutputInfo Engine::outputInfo() {
  std::lock_guard lk(mu_);
  OutputInfo i;
  if (!outputWanted_) return i;
  i.reason = outputReason_;
  if (!device_ || !device_->healthy()) {
    i.state = OutputInfo::kLost;
    if (!i.reason) i.reason = OutputError::kMissing;
    return i;
  }
  i.state = outputReason_ ? OutputInfo::kSubstitute : OutputInfo::kRunning;
  i.mode = active_.mode;
  i.bufferFrames = device_->chosenFrames();
  i.latencyFrames = device_->latencyFrames();
  i.id = device_->deviceId();
  i.name = device_->deviceName();
  return i;
}

int Engine::outputDeviceCount() {
  std::lock_guard lk(mu_);
  AudioDevice* q = outputQueryLocked();
  outputList_ = q ? q->outputs() : std::vector<OutputDeviceInfo>();
  return static_cast<int>(outputList_.size());
}

int Engine::outputDeviceInfo(int index, OutputDeviceInfo* out) {
  std::lock_guard lk(mu_);
  if (!out || index < 0 || index >= static_cast<int>(outputList_.size())) return -1;
  *out = outputList_[static_cast<size_t>(index)];
  return 0;
}

int Engine::outputCaps(const std::string& id, OutputMode mode, OutputCaps* out) {
  const int m = static_cast<int>(mode);
  if (!out || m < 0 || m > 2) return OutputError::kBadArgs;
  *out = {};
  std::lock_guard lk(mu_);
  AudioDevice* q = outputQueryLocked();
  if (!q) return OutputError::kMissing;
  const int r = q->caps(id, mode, sampleRate_, out);
  // Our own exclusive stream is in the way of the question, not of the choice.
  const bool own = r == OutputError::kInUse && active_.mode == OutputMode::Exclusive && device_ && device_->healthy() &&
                   outputTargetLocked({id, mode, 0}) == device_->deviceId();
  if (!own) return r;
  if (out->minFrames <= 0)  // the driver told nothing: at least what plays now
    out->minFrames = out->maxFrames = out->defaultFrames = device_->chosenFrames();
  return 0;
}

}  // namespace musian
