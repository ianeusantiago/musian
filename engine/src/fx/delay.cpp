#include "fx/delay.h"

#include <algorithm>
#include <cstring>

namespace musian {

namespace {
constexpr float kBeats[9] = {0.125f, 0.25f, 0.375f, 0.5f, 0.75f, 1.f, 1.5f, 2.f, 4.f};
constexpr float kTwoPi = 6.28318530718f;
}  // namespace

DelayFx::DelayFx() {
  setParam(0, 0.5f);  // 1/8 dotted
  setParam(1, 0.4f / 0.95f);
  setParam(2, 1.f);
  setParam(3, std::log(8.f) / std::log(20.f));  // 8 kHz
}

void DelayFx::onPrepare() {
  for (auto& b : buf_) b.assign(static_cast<size_t>(sr_) * 4 + 4, 0.f);
}

float DelayFx::targetSamples() const {
  const int step = std::clamp(static_cast<int>(std::lround(param(0) * 8.f)), 0, 8);
  const double bpm = std::max(tempo(), 1.0);
  const double s = kBeats[step] * 60.0 / bpm * sr_;
  return static_cast<float>(std::clamp(s, 1.0, static_cast<double>(buf_[0].size()) - 3.0));
}

void DelayFx::onReset() {
  for (auto& b : buf_) std::fill(b.begin(), b.end(), 0.f);
  w_ = 0;
  sinceAudible_ = static_cast<int>(buf_[0].size());
  time_.set(targetSamples());
  fb_.set(param(1));
  cut_.set(param(3));
  lp_[0] = lp_[1] = 0;
}

int DelayFx::echoDue() const {
  const float d = std::max(time_.cur, targetSamples());  // the longer end of a running glide
  if (static_cast<float>(sinceAudible_) > d) return 0;   // the last audible sample has been read
  return static_cast<int>(d) + sr_ / 100;
}

float DelayFx::read(const std::vector<float>& b, float d) const {
  const int size = static_cast<int>(b.size());
  float pos = static_cast<float>(w_) - d;
  if (pos < 0) pos += static_cast<float>(size);
  int i0 = static_cast<int>(pos);
  if (i0 >= size) i0 = 0;  // a tiny negative pos + size rounds up to size
  const float fr = pos - std::floor(pos);
  const int i1 = i0 + 1 == size ? 0 : i0 + 1;
  return b[i0] + (b[i1] - b[i0]) * fr;
}

void DelayFx::process(float* l, float* r, int n) {
  const float tt = targetSamples(), ft = param(1), ct = param(3);
  const bool ping = param(2) >= 0.5f;
  arm(time_, 0, tt, n);
  arm(fb_, 1, ft, n);
  arm(cut_, 3, ct, n);
  const float tc = 1.f - std::exp(-1.f / (0.05f * static_cast<float>(sr_)));  // 50 ms glide
  const int size = static_cast<int>(buf_[0].size());
  float lastCut = -1, a = 1;
  for (int f = 0; f < n; ++f) {
    const float d = time_.next(tt, tc);
    const float fb = fxmap::lin(fb_.next(ft, smoothCoef_), 0.f, 0.95f);
    const float c = cut_.next(ct, smoothCoef_);
    if (c != lastCut) {
      lastCut = c;
      a = 1.f - std::exp(-kTwoPi * fxmap::expo(c, 1000.f, 20000.f) / static_cast<float>(sr_));
    }
    const float dl = read(buf_[0], d), dr = read(buf_[1], d);
    float wl, wr;
    if (ping) {
      lp_[0] += a * (dr - lp_[0]);
      lp_[1] += a * (dl - lp_[1]);
      wl = 0.5f * (l[f] + r[f]) + fb * lp_[0];
      wr = fb * lp_[1];
    } else {
      lp_[0] += a * (dl - lp_[0]);
      lp_[1] += a * (dr - lp_[1]);
      wl = l[f] + fb * lp_[0];
      wr = r[f] + fb * lp_[1];
    }
    buf_[0][w_] = wl;
    buf_[1][w_] = wr;
    if (++w_ == size) w_ = 0;
    if (std::max(std::fabs(wl), std::fabs(wr)) >= kAudible) sinceAudible_ = 0;
    else if (sinceAudible_ < size) ++sinceAudible_;
    l[f] += dl;
    r[f] += dr;
  }
}

}  // namespace musian
