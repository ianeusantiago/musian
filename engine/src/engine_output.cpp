// Engine: choosing, losing and recovering the output device.
//
// wish_ is what the user chose, active_ what is open. They differ while a
// substitute plays: the wish is missing or refused, and pollOutput() goes back
// to it. Only one device renders at a time: each open device holds a number,
// and the callbacks of any other than liveOutput_ give silence.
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
    liveOutput_.store(n, std::memory_order_seq_cst);
    deviceRunning_.store(true, std::memory_order_release);  // before callbacks start
  }
  const int r = dev->openWith(c, sampleRate_, [this, n](float* out, int frames) {
    if (liveOutput_.load(std::memory_order_seq_cst) == n) renderGuarded(out, frames);
    else if (out && frames > 0) std::memset(out, 0, sizeof(float) * static_cast<size_t>(frames) * 2);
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
  device_ = std::move(dev);
  active_ = c;
  outputLived_ = 0;
  inputs_.resync(device_->bufferFrames());  // drop input captured while no device was rendering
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

// Waits 1, 2, 4 .. 32 polls between tries.
void Engine::waitLongerLocked() {
  outputSkip_ = (1 << outputFails_) - 1;
  outputFails_ = std::min(outputFails_ + 1, 5);
}

void Engine::forgetOutputTroubleLocked() {
  outputDeaths_.fill(0);
  outputFails_ = outputSkip_ = 0;
}

// No (healthy) device: the wish, or the nearest thing to it that opens. A
// stream that dies soon after opening is opened once more; dying again, that
// step is passed over.
void Engine::recoverOutputLocked() {
  if (device_ && !device_->healthy()) {
    int& deaths = outputDeaths_[static_cast<size_t>(outputStep_)];
    deaths = outputLived_ < kOutputSettled ? deaths + 1 : 1;
    if (outputStep_ == 0 && deaths >= kOutputDeaths) {
      outputFails_ = std::max(outputFails_, 2);
      waitLongerLocked();
    }
  }
  closeOutputLocked();
  const OutputConfig steps[kOutputSteps] = {wish_, {wish_.id, OutputMode::Shared, 0}, {}};
  bool died = false;
  for (int i = 0; i < kOutputSteps; ++i) {
    bool twice = false;
    for (int j = 0; j < i; ++j) twice = twice || steps[j] == steps[i];
    if (twice) continue;
    int r = OutputError::kFailed;
    if (outputDeaths_[static_cast<size_t>(i)] >= kOutputDeaths) {
      died = true;
    } else {
      r = openOutputLocked(steps[i]);
    }
    if (i == 0) outputReason_ = r;
    if (r == 0) {
      outputStep_ = i;
      return;
    }
  }
  if (!died) return;  // nothing there: a new device is taken at the next poll
  // All that is there dies: begin again later.
  waitLongerLocked();
  outputDeaths_.fill(0);
}

int Engine::startDevice() {
  std::lock_guard lk(mu_);
  flushLocked();
  outputWanted_ = true;
  if (device_ && device_->healthy()) return 0;
  forgetOutputTroubleLocked();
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
  outputStep_ = 0;
  forgetOutputTroubleLocked();
  return 0;
}

int Engine::pollOutput() {
  std::lock_guard rl(recMu_);
  {
    std::lock_guard lk(mu_);
    if (!outputWanted_) return 0;
    if (!device_ || !device_->healthy()) {
      const bool had = device_ != nullptr;
      if (!had && outputSkip_ > 0) {
        --outputSkip_;
        return 0;
      }
      recoverOutputLocked();
      return had || device_ ? 1 : 0;
    }
    if (++outputLived_ >= kOutputSettled) {
      outputLived_ = kOutputSettled;
      outputDeaths_[static_cast<size_t>(outputStep_)] = 0;
      if (outputStep_ == 0) outputFails_ = outputSkip_ = 0;
    }
  }
  reapRecorderLocked();
  if (recorder_) return 0;  // after the take
  std::lock_guard lk(mu_);
  AudioDevice* q = outputQueryLocked();
  if (!q) return 0;
  const std::string now = device_->deviceId();
  // Where the choice points to now, if that is not what plays: the chosen
  // device came back, or the Windows default changed.
  std::string target;
  bool wished = true;
  if (!wish_.id.empty() && wish_.id != now && q->present(wish_.id)) {
    target = wish_.id;
  } else if (active_.id.empty()) {
    target = q->defaultId();
    wished = wish_.id.empty();
  }
  if (target.empty() || target == now) {
    if (outputReason_ == OutputError::kMissing) outputFails_ = outputSkip_ = 0;  // tried at once when it is back
    return 0;
  }
  if (outputSkip_ > 0) {
    --outputSkip_;
    return 0;
  }
  int r = 0, step = 0;
  if (wished) {
    r = switchOutputLocked(wish_, target);
    outputReason_ = r;
    const OutputConfig same{wish_.id, OutputMode::Shared, 0};
    if (device_ && r != 0 && r != OutputError::kMissing && !(same == wish_)) {
      r = switchOutputLocked(same, target);
      step = 1;
    }
  } else {
    r = switchOutputLocked({}, target);
    step = 2;
  }
  if (!device_) {
    recoverOutputLocked();
    return 1;
  }
  if (r == 0) {
    outputStep_ = step;
    return 1;
  }
  waitLongerLocked();
  return 0;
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
