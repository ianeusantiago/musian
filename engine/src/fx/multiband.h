#pragma once

#include <vector>

#include "fx/effect.h"

namespace musian {

// 3-band compressor (Linkwitz-Riley 24 dB/oct, phase-compensated: the bands
// sum to an all-pass). Params: 0 low crossover, 1 high crossover, both
// 20 Hz..20 kHz (log; the lower of the two always splits low|mid); band b
// (0 low, 1 mid, 2 high) at 2 + 3 * b: threshold -60..0 dB, ratio 1..20, gain
// -18..18 dB; 11 attack 0.1..100 ms (log), 12 release 10..1000 ms (log);
// 13 output ceiling -12..0 dB (zero-latency peak limiter, instant attack,
// 100 ms release; always on, so the output never passes 0 dBFS). Detection per band: stereo-linked peak, as Compressor.
class MultibandFx final : public Effect {
 public:
  static constexpr int kBands = 3;
  MultibandFx();
  int type() const override { return 8; }
  int paramCount() const override { return 14; }
  void onReset() override;
  void process(float* l, float* r, int n) override;
  void alignDry(float* l, float* r, int n) override;  // all-pass of the crossovers

 protected:
  void onPrepare() override;

 private:
  struct Coef {
    float freq01 = -1;
    double a1 = 0, a2 = 0, a3 = 0;
  };
  // Second-order Butterworth (TPT); band-pass output v1, low-pass output v2.
  struct Svf {
    double ic1 = 0, ic2 = 0, v1 = 0, v2 = 0;
    void tick(const Coef& c, double x);
    double low(const Coef& c, double x);
    double high(const Coef& c, double x);
    double allpass(const Coef& c, double x);
  };
  struct Split {  // LR4: low + high = second-order all-pass
    Svf first, lowPass, highPass;
    void tick(const Coef& c, double x, double& low, double& high);
  };
  struct Channel {
    Split lo, hi;
    Svf comp;  // low band: the all-pass the other two get from the hi split
  };
  struct Band {
    Smooth thr, ratio, gain;
    float env = 0;
  };
  void setFreq(Coef& c, float freq01) const;

  Smooth lo_, hi_, ceil_;
  Coef cLo_, cHi_;
  Channel ch_[2];
  Band bands_[kBands];
  float peak_ = 0;
  // Bands summed at unity gain, per sample of the last process(): the dry
  // signal behind the same (moving) crossovers.
  std::vector<float> flat_[2];
};

}  // namespace musian
