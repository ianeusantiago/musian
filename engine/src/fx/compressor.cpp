#include "fx/compressor.h"

#include <algorithm>

namespace musian {

CompressorFx::CompressorFx() {
  setParam(0, 0.7f);                                  // -18 dB
  setParam(1, 3.f / 19.f);                            // 4:1
  setParam(2, 2.f / 3.f);                             // 10 ms
  setParam(3, std::log(12.f) / std::log(100.f));      // 120 ms
  setParam(4, 0.f);                                   // 0 dB
}

void CompressorFx::reset() {
  env_ = 0;
  thr_.cur = fxmap::lin(param(0), -60.f, 0.f);
  ratio_.cur = fxmap::lin(param(1), 1.f, 20.f);
  makeup_.cur = fxmap::dbToGain(fxmap::lin(param(4), 0.f, 24.f));
}

void CompressorFx::process(float* l, float* r, int n) {
  const float sr = static_cast<float>(sr_);
  const float att = std::exp(-1.f / (0.001f * fxmap::expo(param(2), 0.1f, 100.f) * sr));
  const float rel = std::exp(-1.f / (0.001f * fxmap::expo(param(3), 10.f, 1000.f) * sr));
  const float tt = fxmap::lin(param(0), -60.f, 0.f), rt = fxmap::lin(param(1), 1.f, 20.f);
  const float mt = fxmap::dbToGain(fxmap::lin(param(4), 0.f, 24.f));
  const bool sc = param(5) >= 0.5f;
  arm(thr_, 0, tt, n);
  arm(ratio_, 1, rt, n);
  arm(makeup_, 4, mt, n);
  for (int f = 0; f < n; ++f) {
    const float x = !sc ? std::max(std::fabs(l[f]), std::fabs(r[f]))
                    : scL_ ? std::max(std::fabs(scL_[f]), std::fabs(scR_[f]))
                           : 0.f;
    const float a = x > env_ ? att : rel;
    env_ = a * env_ + (1.f - a) * x;
    const float thr = thr_.next(tt, smoothCoef_), ratio = ratio_.next(rt, smoothCoef_);
    const float mk = makeup_.next(mt, smoothCoef_);
    float g = mk;
    if (env_ > 1e-9f) {
      const float over = 20.f * std::log10(env_) - thr;
      if (over > 0) g *= fxmap::dbToGain(-over * (1.f - 1.f / ratio));
    }
    l[f] *= g;
    r[f] *= g;
  }
}

}  // namespace musian
