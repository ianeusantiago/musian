#include "core/loudness.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr double kPi = biquad::kPi;

float powerDb(double p, double offset = 0.0) {
  return p > 0.0 ? std::max(kFloorDb, static_cast<float>(10.0 * std::log10(p) + offset)) : kFloorDb;
}
double lufs(double meanSquare) { return 10.0 * std::log10(meanSquare) - 0.691; }

// BS.1770 gives the two filters at 48 kHz; these are the analogue prototypes
// that reproduce them there, for any rate.
BiquadCoeffs shelf(double rate) {
  constexpr double f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196;
  const double k = std::tan(kPi * std::min(f0, 0.45 * rate) / rate);
  const double vh = std::pow(10.0, gain / 20.0), vb = std::pow(vh, 0.4996667741545416);
  return biquad::normalize(vh + vb * k / q + k * k, 2 * (k * k - vh), vh - vb * k / q + k * k, 1 + k / q + k * k,
                           2 * (k * k - 1), 1 - k / q + k * k);
}
BiquadCoeffs highPass(double rate) {
  constexpr double f0 = 38.13547087602444, q = 0.5003270373238773;
  const double k = std::tan(kPi * std::min(f0, 0.45 * rate) / rate), a0 = 1 + k / q + k * k;
  return {1.0, -2.0, 1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0};
}
}  // namespace

LoudnessMeter::LoudnessMeter(int sampleRate)
    : hopFrames_(std::max(1, sampleRate / 10)),
      k_{shelf(sampleRate), highPass(sampleRate)},
      gate_(static_cast<size_t>(kGateBins)) {
  // Windowed sinc, one row per quarter of a sample (row 0 = the sample itself).
  for (int p = 0; p < kPhases; ++p) {
    double sum = 0.0;
    std::array<double, kTaps> h{};
    for (int t = 0; t < kTaps; ++t) {
      const double x = t - kTaps / 2 + static_cast<double>(p) / kPhases;
      const double w = std::cos(kPi * x / (kTaps + 1));
      h[static_cast<size_t>(t)] = (x == 0.0 ? 1.0 : std::sin(kPi * x) / (kPi * x)) * w * w;
      sum += h[static_cast<size_t>(t)];
    }
    for (int t = 0; t < kTaps; ++t) fir_[static_cast<size_t>(p)][static_cast<size_t>(t)] = static_cast<float>(h[static_cast<size_t>(t)] / sum);
  }
}

void LoudnessMeter::gap() {
  state_ = {};
  lineReal_ = 0;
  cur_ = {};
  curFrames_ = 0;
  hops_ = {};
  sinceGap_ = sinceReset_ = 0;
}

void LoudnessMeter::reset() {
  lineReal_ = 0;
  sinceReset_ = curFrames_ > 0 ? -1 : 0;  // the running hop holds older sound
  std::fill(gate_.begin(), gate_.end(), GateBin{});
  truePeak_ = 0.f;
}

void LoudnessMeter::process(const float* lr, int frames) {
  for (int f = 0; f < frames; ++f) {
    if (lineReal_ < kTaps) ++lineReal_;
    const size_t phases = lineReal_ == kTaps ? kPhases : 1;
    for (size_t c = 0; c < 2; ++c) {
      const float v = lr[static_cast<size_t>(f) * 2 + c];
      const float a = std::fabs(v);
      cur_.peak[c] = std::max(cur_.peak[c], a);
      cur_.energy[c] += static_cast<double>(v) * v;
      const double y = state_[c][1].process(k_[1], state_[c][0].process(k_[0], v));
      cur_.weighted += y * y;
      line_[c][static_cast<size_t>(linePos_)] = line_[c][static_cast<size_t>(linePos_ + kTaps)] = v;
      const float* const x = line_[c].data() + linePos_ + 1;  // oldest first
      truePeak_ = std::max(truePeak_, a);
      for (size_t p = 1; p < phases; ++p) {
        float s = 0.f;
        for (int t = 0; t < kTaps; ++t) s += x[t] * fir_[p][static_cast<size_t>(t)];
        truePeak_ = std::max(truePeak_, std::fabs(s));
      }
    }
    linePos_ = (linePos_ + 1) % kTaps;
    if (++curFrames_ == hopFrames_) endHop();
  }
}

double LoudnessMeter::mean(int hops) const {
  hops = std::min(hops, sinceGap_);
  if (hops == 0) return 0.0;
  double e = 0.0;
  for (int k = 0; k < hops; ++k) e += back(k).weighted;
  return e / (static_cast<double>(hops) * hopFrames_);
}

void LoudnessMeter::endHop() {
  hops_[static_cast<size_t>(nextHop_)] = cur_;
  nextHop_ = (nextHop_ + 1) % kShortHops;
  cur_ = {};
  curFrames_ = 0;
  ++sinceGap_;
  if (++sinceReset_ < kMomentaryHops) return;
  const double e = mean(kMomentaryHops);
  if (!(e > 0.0)) return;
  const double l = lufs(e);
  if (l <= -70.0) return;
  GateBin& b = gate_[static_cast<size_t>(std::min(kGateBins - 1, static_cast<int>((l + 70.0) * kBinsPerLu)))];
  ++b.count;
  b.energy += e;
}

LoudnessMeter::Values LoudnessMeter::values() const {
  Values v;
  v.momentary = powerDb(mean(kMomentaryHops), -0.691);
  v.shortTerm = powerDb(mean(kShortHops), -0.691);
  const auto gated = [&](double above) {
    GateBin all;
    for (const GateBin& b : gate_)
      if (b.count > 0 && b.energy > above * static_cast<double>(b.count)) {
        all.count += b.count;
        all.energy += b.energy;
      }
    return all.count > 0 ? all.energy / static_cast<double>(all.count) : 0.0;
  };
  v.integrated = powerDb(gated(gated(0.0) * 0.1), -0.691);  // -10 LU
  v.truePeak = powerDb(static_cast<double>(truePeak_) * truePeak_);
  for (size_t c = 0; c < 2; ++c) {
    float pk = cur_.peak[c];
    double e = 0.0;
    for (int k = 0; k < kMomentaryHops; ++k) {
      pk = std::max(pk, back(k).peak[c]);
      e += back(k).energy[c];
    }
    v.peak[c] = powerDb(static_cast<double>(pk) * pk);
    v.rms[c] = powerDb(e / (static_cast<double>(std::clamp(sinceGap_, 1, kMomentaryHops)) * hopFrames_));
  }
  return v;
}

}  // namespace musian
