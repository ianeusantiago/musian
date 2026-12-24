#include "core/automation.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
}

float evalCurve(int type, float tension, float v0, float v1, float xf) {
  const double x = std::isfinite(xf) ? std::clamp(static_cast<double>(xf), 0.0, 1.0) : 0.0;
  const double t = std::isfinite(tension) ? std::clamp(static_cast<double>(tension), -1.0, 1.0) : 0.0;
  const double a = v0, d = static_cast<double>(v1) - v0;
  double s = x;
  switch (type) {
    case kCurveDouble: {
      const double e = std::pow(8.0, t);
      s = x < 0.5 ? 0.5 * std::pow(2.0 * x, e) : 1.0 - 0.5 * std::pow(2.0 - 2.0 * x, e);
      break;
    }
    case kCurveHold: return std::clamp(v0, 0.f, 1.f);
    case kCurveStairs:
    case kCurveSmoothStairs: {
      const double n = std::round(4.0 * (1.0 + 12.0 * std::fabs(t)));
      if (type == kCurveStairs) {
        s = x >= 1.0 ? 1.0 : std::floor(x * n) / n;
      } else {
        const double u = x * n, k = std::floor(u), f = u - k;
        s = (k + f * f * (3.0 - 2.0 * f)) / n;
      }
      break;
    }
    case kCurvePulse: {
      const double p = 1.0 + std::round(15.0 * std::fabs(t)), ph = x * p;
      s = x >= 1.0 ? 1.0 : (ph - std::floor(ph) < 0.5 ? 0.0 : 1.0);
      break;
    }
    case kCurveWave: {
      const double w = 1.0 + std::round(15.0 * std::fabs(t));
      const double v = a + d * x + 0.25 * d * std::sin(2.0 * kPi * w * x) * (t < 0 ? -1.0 : 1.0);
      return static_cast<float>(std::clamp(v, 0.0, 1.0));
    }
    case kCurveHalfSine: s = 0.5 - 0.5 * std::cos(kPi * x); break;
    default: s = std::pow(x, std::pow(8.0, t)); break;  // Single
  }
  return static_cast<float>(std::clamp(a + d * s, 0.0, 1.0));
}

float evalAutomation(const Automation& a, double tick) {
  const auto& p = a.points;
  if (p.empty()) return -1.f;
  // Last point with t <= tick (coincident: the later one).
  const auto it = std::upper_bound(p.begin(), p.end(), tick, [](double v, const AutoPoint& q) { return v < q.t; });
  if (it == p.begin()) return p.front().v;
  const AutoPoint& p0 = *(it - 1);
  if (it == p.end()) return p0.v;
  const AutoPoint& p1 = *it;
  const double x = (tick - p0.t) / (p1.t - p0.t);  // p1.t > tick >= p0.t
  return evalCurve(p0.type, p0.tension, p0.v, p1.v, static_cast<float>(x));
}

float evalAutomationEnd(const Automation& a, double end, double frame) {
  const auto& p = a.points;
  if (p.empty()) return -1.f;
  // First point after the last whole frame.
  const auto it = std::upper_bound(p.begin(), p.end(), end - frame, [](double v, const AutoPoint& q) { return v < q.t; });
  if (it == p.begin()) return p.front().v;
  const AutoPoint& p0 = *(it - 1);
  if (it == p.end()) return p0.v;
  const double t = it->t <= end + frame ? it->t : end;
  const float x = static_cast<float>((t - p0.t) / (it->t - p0.t));
  // The last stair is only reached by a jump on the end.
  return evalCurve(p0.type, p0.tension, p0.v, it->v, p0.type == kCurveStairs ? std::min(x, std::nextafter(1.f, 0.f)) : x);
}

}  // namespace musian
