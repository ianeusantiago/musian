#pragma once

#include <memory>

#include "fx/effect.h"

namespace musian {

// Types: 0 none, 1 filter, 2 delay, 3 reverb, 4 compressor, 5 limiter,
// 6 distortion, 7 parametric EQ, 8 multiband compressor, 9 gate, 10 transient
// shaper, 11 chorus, 12 flanger, 13 phaser, 14 saturation, 15 bitcrusher,
// 16 utility, 17 visualizer.
constexpr int kFxTypes = 18;
// Control thread: a prepared effect, or null for 0/unknown types.
std::unique_ptr<Effect> makeEffect(int type, int sampleRate, double bpm = 120.0);
// Parameter count, 0 for none, -1 for unknown types.
int fxParamCount(int type);

}  // namespace musian
