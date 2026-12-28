#pragma once

#include <algorithm>
#include <cmath>

#include "core/pan_law.h"

namespace musian {

// Gains by the pan law while volume and pan go linearly from what they were to
// what they are: exact every 8 frames from where the ramp began (whatever the
// blocks), and a line between. Audio thread.
struct GainRamp {
  double fromVolume = 0.0, fromPan = 0.0, volume = 0.0, pan = 0.0;
  double panOff = 0.0;  // of the voice
  int law = 0;          // PanLaw
  int left = 0, total = 1;  // at the block's first frame

  bool on(int f) const { return left > f; }
  // In force at frame f of the block: k = volume x sqrt 2, pan clamped.
  void at(int f, double& p, double& k) const { point(left - f, p, k); }
  void gains(int f, float& l, float& r) {
    const int l0 = left - f, into = (total - l0) % kStep;
    if (l0 + into != cell_) {
      cell_ = l0 + into;
      corner(cell_, aL_, aR_);
      corner(std::max(0, cell_ - kStep), bL_, bR_);
    }
    const float w = static_cast<float>(into) / static_cast<float>(std::min(kStep, cell_));
    l = aL_ + (bL_ - aL_) * w;
    r = aR_ + (bR_ - aR_) * w;
  }

 private:
  static constexpr int kStep = 8;
  void point(int remaining, double& p, double& k) const {
    const double w = static_cast<double>(remaining) / total;
    p = std::clamp(pan + (fromPan - pan) * w + panOff, -1.0, 1.0);
    k = (volume + (fromVolume - volume) * w) * std::sqrt(2.0);
  }
  void corner(int remaining, float& l, float& r) const {
    double p = 0.0, k = 0.0;
    point(remaining, p, k);
    double gl = 0.0, gr = 0.0;
    panLawGains(law, p, k, gl, gr);
    l = static_cast<float>(gl);
    r = static_cast<float>(gr);
  }
  int cell_ = -1;
  float aL_ = 0.f, aR_ = 0.f, bL_ = 0.f, bR_ = 0.f;
};

}  // namespace musian
