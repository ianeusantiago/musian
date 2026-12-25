// Engine: choosing, losing and recovering the output device.
//
// wish_ is what the user chose, active_ what is open. They differ while a
// substitute plays: the wish is missing or refused, and pollOutput() goes back
// to it. Only one device renders at a time: each open device holds a number,
// and the callbacks of any other than liveOutput_ give silence.
//
// While any output can play, one does: what is waited for is only another try
// of an endpoint and mode that already failed (outputTrouble_).
#include <algorithm>
#include <cstring>
#include <utility>

#include "engine.h"

namespace musian {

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

// Opens `c` as device_. With a healthy device_ playing, the new one is silent
// until the old one is closed; on failure the old one plays on untouched.
int Engine::openOutputLocked(const OutputConfig& c) {
  auto dev = factory_ ? factory_() : nullptr;
  if (!dev) return OutputError::kMissing;
  const bool handover = device_ != nullptr;
  const int n = ++outputSerial_;
  if (!handover) {
    beforeOutputRendersLocked();
    outputFrames_.store(0, std::memory_order_relaxed);
    liveOutput_.store(n, std::memory_order_seq_cst);
    deviceRunning_.store(true, std::memory_order_release);  // before callbacks start
  }
  const int r = dev->openWith(c, sampleRate_, [this, n](float* out, int frames) {
    if (liveOutput_.load(std::memory_order_seq_cst) == n) {
      renderGuarded(out, frames);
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
    outputFrames_.store(0, std::memory_order_relaxed);
    liveOutput_.store(n, std::memory_order_seq_cst);
  }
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

// What to play, best first: the choice, the same device in shared mode, the
// Windows default. After those, any other output.
std::vector<Engine::OutputStep> Engine::outputStepsLocked() {
  AudioDevice* q = outputQueryLocked();
  const std::string def = q ? q->defaultId() : std::string();
  const std::string own = wish_.id.empty() ? def : wish_.id;
  std::vector<OutputStep> steps{{wish_, own}};
  const OutputConfig same{wish_.id, OutputMode::Shared, 0};
  if (!(same == wish_)) steps.push_back({same, own});
  if (!wish_.id.empty()) steps.push_back({{}, def});
  return steps;
}

bool Engine::outputsChangedLocked() {
  AudioDevice* q = outputQueryLocked();
  if (!q) return false;
  std::string now = q->fingerprint();
  if (now == outputPrint_) return false;
  outputPrint_ = std::move(now);
  outputTrouble_.clear();
  return true;
}

// No (healthy) device: the best that opens now.
void Engine::recoverOutputLocked() {
  const bool changed = outputsChangedLocked();
  AudioDevice* q = outputQueryLocked();
  if (device_) {
    const OutputKey key{device_->deviceId(), active_.mode};
    if (outputFrames_.load(std::memory_order_relaxed) >= int64_t{kOutputSteadySeconds} * sampleRate_) {
      outputTrouble_.erase(key);
    } else if (!changed && q && q->present(key.first)) {  // else it was unplugged or got another format
      OutputTrouble& t = outputTrouble_[key];
      t.wait = t.deaths == 0 ? 0 : std::min(1 << std::min(t.deaths - 1, 6), kOutputMaxWait);  // the first time: again at once
      ++t.deaths;
    }
    closeOutputLocked();
  }
  auto tryOne = [&](const OutputStep& s) {
    const auto t = outputTrouble_.find({s.endpoint, s.config.mode});
    if (t != outputTrouble_.end() && t->second.deaths > 0 && t->second.wait > 0) return OutputError::kFailed;
    return openOutputLocked(s.config);
  };
  const std::vector<OutputStep> steps = outputStepsLocked();
  for (size_t i = 0; i < steps.size(); ++i) {
    const int r = tryOne(steps[i]);
    if (i == 0) outputReason_ = r;
    if (r == 0) return;
  }
  if (!q) return;
  for (const OutputDeviceInfo& d : q->outputs()) {
    const bool tried = std::any_of(steps.begin(), steps.end(), [&](const OutputStep& s) {
      return s.endpoint == d.id && s.config.mode == OutputMode::Shared;
    });
    if (!tried && tryOne({{d.id, OutputMode::Shared, 0}, d.id}) == 0) return;
  }
}

// A healthy device plays: goes to something better than it, if there is.
int Engine::improveOutputLocked() {
  const bool changed = (outputReason_ || !outputTrouble_.empty()) && outputsChangedLocked();
  AudioDevice* q = outputQueryLocked();
  if (!q) return 0;
  const std::string now = device_->deviceId();
  const std::vector<OutputStep> steps = outputStepsLocked();
  for (size_t i = 0; i < steps.size(); ++i) {
    const auto& [c, endpoint] = steps[i];
    if (endpoint == now && c.mode == active_.mode && c.bufferFrames == active_.bufferFrames) {
      if (i == 0) outputReason_ = 0;
      return 0;  // the best there is
    }
    if (endpoint.empty() || !q->present(endpoint)) {
      if (i == 0) outputReason_ = OutputError::kMissing;
      continue;
    }
    // The same device in another mode cannot be tried without cutting the sound.
    if (endpoint == now && !changed) continue;
    const OutputKey key{endpoint, c.mode};
    if (const auto t = outputTrouble_.find(key); t != outputTrouble_.end()) {
      // It opened and did not play. Only the Windows default is worth another
      // silent moment: what plays now is then neither it nor the choice.
      if (t->second.deaths > 1 && !(c == OutputConfig{})) continue;
      if (t->second.wait > 0) continue;
    }
    const int r = switchOutputLocked(c, endpoint);
    if (i == 0) outputReason_ = r;
    if (r == 0) return 1;
    OutputTrouble& t = outputTrouble_[key];
    t.wait = std::min(1 << std::min(t.refusals++, 6), kOutputMaxWait);
    if (!device_) {
      recoverOutputLocked();
      return 1;
    }
  }
  return 0;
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
  outputTrouble_.clear();  // the user asks: everything gets its chance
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
  return 0;
}

int Engine::pollOutput() {
  std::lock_guard rl(recMu_);
  {
    std::lock_guard lk(mu_);
    if (!outputWanted_) return 0;
    for (auto& [key, t] : outputTrouble_)
      if (t.wait > 0) --t.wait;
    if (!device_ || !device_->healthy()) {
      const bool had = device_ != nullptr;
      recoverOutputLocked();
      return had || device_ ? 1 : 0;
    }
    if (outputFrames_.load(std::memory_order_relaxed) >= int64_t{kOutputSteadySeconds} * sampleRate_)
      outputTrouble_.erase({device_->deviceId(), active_.mode});
  }
  reapRecorderLocked();
  if (recorder_) return 0;  // after the take
  std::lock_guard lk(mu_);
  return improveOutputLocked();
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
