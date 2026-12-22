#pragma once

#include "fx/effect.h"

namespace musian {

// 7-band parametric EQ. Params, band b (0..6) at 4 * b: +0 type (k / 7: 0 off,
// 1 low-pass, 2 high-pass, 3 band-pass, 4 notch, 5 low shelf, 6 high shelf,
// 7 bell), +1 freq 20 Hz..20 kHz (log), +2 gain -18..18 dB (shelves and bell),
// +3 Q 0.1..18 (log; shelves use at most 2, above that they would ring up to
// +42 dB). 28 output gain -18..18 dB.
// Each band is a TPT state-variable filter with the response of the Audio EQ
// Cookbook biquad (stable under fast sweeps). A band that does nothing (off,
// or shelf/bell at 0 dB) passes its input bit-exactly.
class ParamEqFx final : public Effect {
 public:
  static constexpr int kBands = 7;
  static constexpr int kOutput = kBands * 4;
  ParamEqFx();
  int type() const override { return 7; }
  int paramCount() const override { return kOutput + 1; }
  void onReset() override;
  float smoothedForTest(int k) const override;
  void process(float* l, float* r, int n) override;

 private:
  enum Type { kOff = 0, kLowPass, kHighPass, kBandPass, kNotch, kLowShelf, kHighShelf, kBell };
  struct Band {
    Smooth freq, gain, q;  // freq and Q normalised, gain in dB
    int type = kOff;       // the type sounding now
    float wet = 1;         // a type change fades out, switches, fades in
    float lastFreq = -1, lastGain = 0, lastQ = -1;
    int lastType = -1;
    double a1 = 0, a2 = 0, a3 = 0, m0 = 1, m1 = 0, m2 = 0;
    double ic1[2]{}, ic2[2]{};
    void clear() { ic1[0] = ic1[1] = ic2[0] = ic2[1] = 0; }
  };
  void coeffs(Band& b, float freq01, float gainDb, float q01) const;
  void processBand(int index, float* l, float* r, int n);

  Band bands_[kBands];
  Smooth out_;
};

}  // namespace musian
