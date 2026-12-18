#include "core/timeline.h"

#include <algorithm>
#include <cmath>

namespace musian {

namespace {
constexpr int kChunk = 256;
constexpr double kPi = 3.14159265358979323846;
constexpr size_t kCachedTracks = 128;

struct Gains {
  double l, r;
};

Gains panGains(const Track& t) {
  double pan = static_cast<double>(t.pan);
  if (!std::isfinite(pan)) pan = 0.0;
  pan = std::clamp(pan, -1.0, 1.0);
  const double a = (pan + 1.0) * kPi / 4.0;
  const double k = static_cast<double>(t.volume) * std::sqrt(2.0);
  return {k * std::cos(a), k * std::sin(a)};
}
}  // namespace

void renderTimeline(const TimelineSnapshot& snap, int64_t frame, int n, float* outL,
                    float* outR) {
  bool anySolo = false;
  for (const Track& t : snap.tracks) {
    if (t.solo) {
      anySolo = true;
      break;
    }
  }

  // Fixed stack cache (no heap); tracks beyond it are computed per chunk.
  Gains cache[kCachedTracks];
  for (size_t i = 0; i < snap.tracks.size() && i < kCachedTracks; ++i)
    cache[i] = panGains(snap.tracks[i]);

  for (int base = 0; base < n; base += kChunk) {
    const int cn = std::min(kChunk, n - base);
    double accL[kChunk] = {};
    double accR[kChunk] = {};
    const int64_t cStart = frame + base;
    const int64_t cEnd = cStart + cn;

    for (size_t ti = 0; ti < snap.tracks.size(); ++ti) {
      const Track& t = snap.tracks[ti];
      if (t.mute || (anySolo && !t.solo)) continue;
      const Gains gn = ti < kCachedTracks ? cache[ti] : panGains(t);
      const double gL = gn.l;
      const double gR = gn.r;

      for (const Clip& c : t.clips) {
        const AudioBuffer* b = c.buffer.get();
        if (!b || b->channels < 1 || b->data.empty() || c.length <= 0 || c.mute) continue;
        const int64_t lo = std::max(cStart, c.start);
        const int64_t hi = std::min(cEnd, c.start + c.length);
        if (lo >= hi) continue;
        const float* srcL = b->data[0].data();
        const bool stereo = b->channels > 1 && b->data.size() > 1;
        const float* srcR = stereo ? b->data[1].data() : srcL;
        int64_t avail = std::min<int64_t>(b->frames, static_cast<int64_t>(b->data[0].size()));
        if (stereo) avail = std::min<int64_t>(avail, static_cast<int64_t>(b->data[1].size()));
        const double g = static_cast<double>(c.gain);
        for (int64_t tt = lo; tt < hi; ++tt) {
          const int64_t s = c.offset + (tt - c.start);
          if (s < 0 || s >= avail) continue;
          const int i = static_cast<int>(tt - cStart);
          accL[i] += g * gL * static_cast<double>(srcL[s]);
          accR[i] += g * gR * static_cast<double>(srcR[s]);
        }
      }
    }

    for (int i = 0; i < cn; ++i) {
      const float l = static_cast<float>(accL[i]);
      const float r = static_cast<float>(accR[i]);
      outL[base + i] = std::isfinite(l) ? l : 0.0f;
      outR[base + i] = std::isfinite(r) ? r : 0.0f;
    }
  }
}

}  // namespace musian
