#include "fx/fx_factory.h"

#include "fx/compressor.h"
#include "fx/delay.h"
#include "fx/distortion.h"
#include "fx/filter.h"
#include "fx/gate.h"
#include "fx/limiter.h"
#include "fx/multiband.h"
#include "fx/param_eq.h"
#include "fx/reverb.h"
#include "fx/transient.h"

namespace musian {

std::unique_ptr<Effect> makeEffect(int type, int sampleRate, double bpm) {
  std::unique_ptr<Effect> e;
  switch (type) {
    case 1: e = std::make_unique<FilterFx>(); break;
    case 2: e = std::make_unique<DelayFx>(); break;
    case 3: e = std::make_unique<ReverbFx>(); break;
    case 4: e = std::make_unique<CompressorFx>(); break;
    case 5: e = std::make_unique<LimiterFx>(); break;
    case 6: e = std::make_unique<DistortionFx>(); break;
    case 7: e = std::make_unique<ParamEqFx>(); break;
    case 8: e = std::make_unique<MultibandFx>(); break;
    case 9: e = std::make_unique<GateFx>(); break;
    case 10: e = std::make_unique<TransientFx>(); break;
    default: return nullptr;
  }
  e->setTempo(bpm);
  e->prepare(sampleRate);
  return e;
}

int fxParamCount(int type) {
  static constexpr int kCounts[kFxTypes] = {0,  3,  4,  4,  6,  2,  3,  29, 14,
                                            6,  3,  -1, -1, -1, -1, -1, -1};
  return type >= 0 && type < kFxTypes ? kCounts[type] : -1;
}

}  // namespace musian
