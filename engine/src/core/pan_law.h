#pragma once

#include <cmath>

namespace musian {

// How a pan of a channel, track or note (-1..1) becomes two gains. A centred
// sound keeps its level with both. (Mixer inserts balance instead of panning,
// and the pans inside an instrument are part of its sound: always circular.)
struct PanLaw {
  static constexpr int kCircular = 0;    // equal power: +3 dB at the sides
  static constexpr int kTriangular = 1;  // linear: +6 dB at the sides
};

// k = gain x sqrt 2. The circular expressions must stay as they are: old
// projects render bit for bit.
inline void panLawGains(int law, double pan, double k, double& l, double& r) {
  if (law == PanLaw::kTriangular) {
    const double g = k / std::sqrt(2.0);
    l = g * (1.0 - pan);
    r = g * (1.0 + pan);
    return;
  }
  const double a = (pan + 1.0) * 3.14159265358979323846 / 4.0;
  l = k * std::cos(a);
  r = k * std::sin(a);
}

}  // namespace musian
