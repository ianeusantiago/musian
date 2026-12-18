#include "fx/fx_factory.h"

#include "fx/compressor.h"
#include "fx/delay.h"
#include "fx/distortion.h"
#include "fx/filter.h"
#include "fx/limiter.h"
#include "fx/reverb.h"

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
    default: return nullptr;
  }
  e->setTempo(bpm);
  e->prepare(sampleRate);
  return e;
}

int fxParamCount(int type) {
  static constexpr int kCounts[kFxTypes] = {0, 3, 4, 4, 5, 2, 3};
  return type >= 0 && type < kFxTypes ? kCounts[type] : -1;
}

}  // namespace musian
