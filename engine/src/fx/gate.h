#pragma once

#include "fx/effect.h"

namespace musian {

// Stereo-linked noise gate. Params: 0 threshold -80..0 dB, 1 range 0..80 dB
// (attenuation while closed), 2 attack 0.1..100 ms (log), 3 hold 10..510 ms,
// 4 release 10..1000 ms (log), 5 sidechain (< 0.5 off, >= 0.5 on: detect on
// the insert's sidechain buffer; silence when there is none).
// Opens on a sample at the threshold; closes once every sample has stayed
// 3 dB under it for the hold time (at least 10 ms: bridges the half-waves of
// a bass note).
class GateFx final : public Effect {
 public:
  GateFx();
  int type() const override { return 9; }
  int paramCount() const override { return 6; }
  void onReset() override;
  void process(float* l, float* r, int n) override;

 private:
  Smooth floor_;     // closed gain
  double gain_ = 0;  // applied gain
  bool open_ = false;
  int left_ = 0;  // frames until an open gate closes
};

}  // namespace musian
