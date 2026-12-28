#include "fx/gate.h"

#include <algorithm>

namespace musian {

namespace {
constexpr float kHysteresisDb = 3.f;
constexpr float kMinHoldMs = 10.f, kMaxHoldMs = 510.f;
float closedGain(float v01) { return fxmap::dbToGain(fxmap::lin(v01, 0.f, -80.f)); }
}  // namespace

GateFx::GateFx() {
  setParam(0, 0.5f);                              // -40 dB
  setParam(1, 1.f);                               // 80 dB
  setParam(2, 1.f / 3.f);                         // 1 ms
  setParam(3, 0.1f);                              // 60 ms
  setParam(4, 0.5f);                              // 100 ms
  setParam(5, 0.f);                               // own signal
}

void GateFx::onReset() {
  floor_.set(closedGain(param(1)));
  gain_ = floor_.cur;
  open_ = false;
  left_ = 0;
}

void GateFx::process(float* l, float* r, int n) {
  const double sr = sr_;
  const float openAt = fxmap::dbToGain(fxmap::lin(param(0), -80.f, 0.f));
  const float closeAt = openAt * fxmap::dbToGain(-kHysteresisDb);
  const double att = 1.0 - std::exp(-1000.0 / (static_cast<double>(fxmap::expo(param(2), 0.1f, 100.f)) * sr));
  const double rel = 1.0 - std::exp(-1000.0 / (static_cast<double>(fxmap::expo(param(4), 10.f, 1000.f)) * sr));
  const int stay = static_cast<int>(
      std::lround(static_cast<double>(fxmap::lin(param(3), kMinHoldMs, kMaxHoldMs)) * 0.001 * sr));
  const float ft = closedGain(param(1));
  const bool sc = param(5) >= 0.5f;
  arm(floor_, 1, ft, n);
  if (takeSettle() && !sc) {  // closed, at its floor (a sidechain may hold it open)
    gain_ = static_cast<double>(ft);
    open_ = false;
    left_ = 0;
  }
  for (int f = 0; f < n; ++f) {
    const float x = !sc    ? std::max(std::fabs(l[f]), std::fabs(r[f]))
                    : scL_ ? std::max(std::fabs(scL_[f]), std::fabs(scR_[f]))
                           : 0.f;
    if (x >= openAt || (open_ && x >= closeAt)) {
      open_ = true;
      left_ = stay;
    } else if (open_ && --left_ < 0) {
      open_ = false;
    }
    const double target = static_cast<double>(floor_.settle(ft, smoothCoef_, 1e-7f));
    const double to = open_ ? 1.0 : target;
    gain_ += (to - gain_) * (open_ ? att : rel);
    if (std::fabs(to - gain_) < 1e-7) gain_ = to;
    const float g = static_cast<float>(gain_);
    l[f] *= g;
    r[f] *= g;
  }
}

}  // namespace musian
