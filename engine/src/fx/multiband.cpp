#include "fx/multiband.h"

#include <algorithm>

#include "core/mixer.h"

namespace musian {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kK = 1.41421356237309504880;  // 1/Q, Butterworth
constexpr float kLimiterReleaseSec = 0.1f;
}  // namespace

MultibandFx::MultibandFx() {
  setParam(0, 1.f / 3.f);  // 200 Hz
  setParam(1, 2.f / 3.f);  // 2 kHz
  for (int b = 0; b < kBands; ++b) {
    setParam(2 + b * 3, 0.7f);        // -18 dB
    setParam(3 + b * 3, 1.f / 19.f);  // 2:1
    setParam(4 + b * 3, 0.5f);        // 0 dB
  }
  setParam(11, 2.f / 3.f);                         // 10 ms
  setParam(12, std::log(12.f) / std::log(100.f));  // 120 ms
  setParam(13, 1.f);                               // 0 dB
}

void MultibandFx::Svf::tick(const Coef& c, double x) {
  const double v3 = x - ic2;
  v1 = c.a1 * ic1 + c.a2 * v3;
  v2 = ic2 + c.a2 * ic1 + c.a3 * v3;
  ic1 = 2 * v1 - ic1;
  ic2 = 2 * v2 - ic2;
}
double MultibandFx::Svf::low(const Coef& c, double x) {
  tick(c, x);
  return v2;
}
double MultibandFx::Svf::high(const Coef& c, double x) {
  tick(c, x);
  return x - kK * v1 - v2;
}
double MultibandFx::Svf::allpass(const Coef& c, double x) {
  tick(c, x);
  return x - 2 * kK * v1;
}
void MultibandFx::Split::tick(const Coef& c, double x, double& low, double& high) {
  const double h = first.high(c, x);
  low = lowPass.low(c, first.v2);
  high = highPass.high(c, h);
}

void MultibandFx::setFreq(Coef& c, float freq01) const {
  if (freq01 == c.freq01) return;
  c.freq01 = freq01;
  const double sr = sr_;
  const double fc = std::min(static_cast<double>(fxmap::expo(freq01, 20.f, 20000.f)), 0.49 * sr);
  const double g = std::tan(kPi * fc / sr);
  c.a1 = 1.0 / (1.0 + g * (g + kK));
  c.a2 = g * c.a1;
  c.a3 = g * c.a2;
}

void MultibandFx::onPrepare() {
  for (auto& b : flat_) b.assign(static_cast<size_t>(Mixer::kMaxBlock), 0.f);
}

void MultibandFx::onReset() {
  lo_.set(param(0));
  hi_.set(param(1));
  cLo_ = cHi_ = Coef{};
  for (int b = 0; b < kBands; ++b) {
    bands_[b].thr.set(fxmap::lin(param(2 + b * 3), -60.f, 0.f));
    bands_[b].ratio.set(fxmap::lin(param(3 + b * 3), 1.f, 20.f));
    bands_[b].gain.set(fxmap::dbToGain(fxmap::lin(param(4 + b * 3), -18.f, 18.f)));
    bands_[b].env = 0;
  }
  ceil_.set(fxmap::dbToGain(fxmap::lin(param(13), -12.f, 0.f)));
  ch_[0] = ch_[1] = Channel{};
  peak_ = 0;
}

void MultibandFx::process(float* l, float* r, int n) {
  const float sr = static_cast<float>(sr_);
  const float att = std::exp(-1.f / (0.001f * fxmap::expo(param(11), 0.1f, 100.f) * sr));
  const float rel = std::exp(-1.f / (0.001f * fxmap::expo(param(12), 10.f, 1000.f) * sr));
  const float limRel = std::exp(-1.f / (kLimiterReleaseSec * sr));
  const float lt = param(0), ht = param(1);
  const float ct = fxmap::dbToGain(fxmap::lin(param(13), -12.f, 0.f));
  float tt[kBands], rt[kBands], gt[kBands];
  arm(lo_, 0, lt, n);
  arm(hi_, 1, ht, n);
  arm(ceil_, 13, ct, n);
  for (int b = 0; b < kBands; ++b) {
    tt[b] = fxmap::lin(param(2 + b * 3), -60.f, 0.f);
    rt[b] = fxmap::lin(param(3 + b * 3), 1.f, 20.f);
    gt[b] = fxmap::dbToGain(fxmap::lin(param(4 + b * 3), -18.f, 18.f));
    arm(bands_[b].thr, 2 + b * 3, tt[b], n);
    arm(bands_[b].ratio, 3 + b * 3, rt[b], n);
    arm(bands_[b].gain, 4 + b * 3, gt[b], n);
  }
  for (int f = 0; f < n; ++f) {
    const float a = lo_.settle(lt, smoothCoef_, 1e-6f), c = hi_.settle(ht, smoothCoef_, 1e-6f);
    setFreq(cLo_, std::min(a, c));
    setFreq(cHi_, std::max(a, c));
    double y[2][kBands];
    const float in[2] = {l[f], r[f]};
    for (int k = 0; k < 2; ++k) {
      double low = 0, rest = 0;
      ch_[k].lo.tick(cLo_, in[k], low, rest);
      y[k][0] = ch_[k].comp.allpass(cHi_, low);
      ch_[k].hi.tick(cHi_, rest, y[k][1], y[k][2]);
    }
    if (f < Mixer::kMaxBlock)
      for (int k = 0; k < 2; ++k)
        flat_[k][static_cast<size_t>(f)] = static_cast<float>(y[k][0] + y[k][1] + y[k][2]);
    double sum[2] = {0, 0};
    for (int b = 0; b < kBands; ++b) {
      Band& bd = bands_[b];
      const float x = static_cast<float>(std::max(std::fabs(y[0][b]), std::fabs(y[1][b])));
      const float e = x > bd.env ? att : rel;
      bd.env = e * bd.env + (1.f - e) * x;
      const float thr = bd.thr.next(tt[b], smoothCoef_), ratio = bd.ratio.next(rt[b], smoothCoef_);
      float g = bd.gain.next(gt[b], smoothCoef_);
      if (bd.env > 1e-9f) {
        const float over = 20.f * std::log10(bd.env) - thr;
        if (over > 0) g *= fxmap::dbToGain(-over * (1.f - 1.f / ratio));
      }
      sum[0] += y[0][b] * static_cast<double>(g);
      sum[1] += y[1][b] * static_cast<double>(g);
    }
    const float ceil = ceil_.next(ct, smoothCoef_);
    const float oL = static_cast<float>(sum[0]), oR = static_cast<float>(sum[1]);
    peak_ = std::max(std::max(std::fabs(oL), std::fabs(oR)), peak_ * limRel);
    const float g = peak_ > ceil ? ceil / peak_ : 1.f;
    l[f] = std::clamp(oL * g, -ceil, ceil);
    r[f] = std::clamp(oR * g, -ceil, ceil);
  }
}

void MultibandFx::alignDry(float* l, float* r, int n) {
  const int m = std::min(n, Mixer::kMaxBlock);
  std::copy_n(flat_[0].begin(), m, l);
  std::copy_n(flat_[1].begin(), m, r);
}

}  // namespace musian
