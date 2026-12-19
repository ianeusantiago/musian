#pragma once

#include <algorithm>
#include <cmath>

namespace musian::synth {

// DAHDSR envelope, per sample. Stage lengths in samples (attack/decay/release
// at least 1 ms worth is enforced by the caller). Attack is linear; decay and
// release follow an exponential-shaped curve that lands exactly on its target
// at the stage end. gateOn() restarts from the current level and gateOff()
// releases from the current level, whatever the stage (no jumps).
class Envelope {
 public:
  enum Stage { kIdle, kDelay, kAttack, kHold, kDecay, kSustain, kRelease };

  void setStages(float delay, float attack, float hold, float decay, float sustain, float release) {
    delay_ = std::max(0.f, delay);
    attack_ = std::max(1.f, attack);
    hold_ = std::max(0.f, hold);
    decay_ = std::max(1.f, decay);
    sustain_ = std::clamp(sustain, 0.f, 1.f);
    release_ = std::max(1.f, release);
  }
  void gateOn() {
    from_ = level_;
    enter(delay_ > 0.5f ? kDelay : kAttack);
  }
  void gateOff() {
    if (stage_ == kIdle || stage_ == kRelease) return;
    from_ = level_;
    enter(kRelease);
  }
  void reset() {
    level_ = 0.f;
    stage_ = kIdle;
  }
  bool idle() const { return stage_ == kIdle; }
  bool releasing() const { return stage_ == kRelease; }
  float level() const { return level_; }
  Stage stage() const { return stage_; }

  float next() {
    switch (stage_) {
      case kIdle: return level_ = 0.f;
      case kDelay:
        if (++pos_ >= len_) enter(kAttack);
        return level_;  // holds the level it started from (0 on a fresh voice)
      case kAttack:
        ++pos_;
        level_ = from_ + (1.f - from_) * std::min(1.f, static_cast<float>(pos_) / len_);
        if (pos_ >= len_) {
          level_ = 1.f;
          enter(hold_ > 0.5f ? kHold : kDecay);
        }
        return level_;
      case kHold:
        if (++pos_ >= len_) enter(kDecay);
        return level_ = 1.f;
      case kDecay:
        if (curve(sustain_)) stage_ = kSustain;
        return level_;
      case kSustain: return level_ = sustain_;
      case kRelease:
        if (curve(0.f)) stage_ = kIdle;
        return level_;
    }
    return level_;
  }

 private:
  static constexpr float kK = 5.f;  // curvature of decay/release
  void enter(Stage s) {
    stage_ = s;
    pos_ = 0;
    switch (s) {
      case kDelay: len_ = delay_; break;
      case kAttack: len_ = attack_; break;
      case kHold: len_ = hold_; break;
      case kDecay:
        len_ = decay_;
        from_ = level_;
        break;
      case kRelease: len_ = release_; break;
      default: len_ = 1.f; break;
    }
    e_ = 1.f;
    r_ = std::exp(-kK / len_);
  }
  // Exponential-shaped segment from from_ to target; true when finished.
  bool curve(float target) {
    ++pos_;
    e_ *= r_;
    constexpr float kE = 0.006737947f;  // exp(-kK)
    const float shape = std::max(0.f, (e_ - kE) / (1.f - kE));
    level_ = target + (from_ - target) * shape;
    if (static_cast<float>(pos_) >= len_) {
      level_ = target;
      return true;
    }
    return false;
  }

  Stage stage_ = kIdle;
  float level_ = 0.f, from_ = 0.f;
  float delay_ = 0, attack_ = 48, hold_ = 0, decay_ = 48, sustain_ = 1, release_ = 48;
  float len_ = 1.f, e_ = 1.f, r_ = 1.f;
  int pos_ = 0;
};

}  // namespace musian::synth
