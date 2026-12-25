#include "fx/fx_factory.h"

#include "fx/bitcrusher.h"
#include "fx/chorus.h"
#include "fx/compressor.h"
#include "fx/delay.h"
#include "fx/distortion.h"
#include "fx/filter.h"
#include "fx/flanger.h"
#include "fx/gate.h"
#include "fx/limiter.h"
#include "fx/multiband.h"
#include "fx/param_eq.h"
#include "fx/phaser.h"
#include "fx/reverb.h"
#include "fx/saturation.h"
#include "fx/transient.h"
#include "fx/utility.h"
#include "fx/visualizer.h"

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
    case 11: e = std::make_unique<ChorusFx>(); break;
    case 12: e = std::make_unique<FlangerFx>(); break;
    case 13: e = std::make_unique<PhaserFx>(); break;
    case 14: e = std::make_unique<SaturationFx>(); break;
    case 15: e = std::make_unique<BitcrusherFx>(); break;
    case 16: e = std::make_unique<UtilityFx>(); break;
    case 17: e = std::make_unique<VisualizerFx>(); break;
    default: return nullptr;
  }
  e->setTempo(bpm);
  e->prepare(sampleRate);
  return e;
}

int fxParamCount(int type) {
  static constexpr int kCounts[kFxTypes] = {0, 3, 4, 4, 6, 2, 3, 29, 14, 6, 3, 6, 5, 6, 4, 4, 7, 8};
  return type >= 0 && type < kFxTypes ? kCounts[type] : -1;
}

}  // namespace musian
