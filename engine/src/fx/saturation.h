#pragma once

#include "fx/effect.h"

namespace musian {

// Saturation with 2x oversampling around the shaper and no DC at the output.
// Params: 0 drive 0..36 dB, 1 type round(v*3) (0 tape, 1 tube, 2 soft clip,
// 3 hard clip), 2 tone -6..6 dB (tilt around 1 kHz, 0.5 = flat), 3 output
// -24..24 dB. Order: drive, shaper, DC blocker, tone, output.
class SaturationFx final : public Effect {
 public:
  SaturationFx();
  int type() const override { return 14; }
  int paramCount() const override { return 4; }
  void onReset() override;
  void process(float* l, float* r, int n) override;
  void alignDry(float* l, float* r, int n) override;  // all-pass of the oversampler

 private:
  static constexpr int kTypes = 4;
  static constexpr int kSections = 4;
  // Half-band polyphase all-pass pair (one side of the 2x oversampler).
  struct HalfBand {
    float xa[kSections], ya[kSections], xb[kSections], yb[kSections];
  };
  struct Channel {
    HalfBand up, down;
    float dc, lp;
  };
  int shape() const;
  Channel ch_[2]{};
  HalfBand dry_[2]{};
  Smooth drive_, tone_, out_, weight_[kTypes];
};

}  // namespace musian
