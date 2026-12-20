#include "core/tempo_map.h"

#include <algorithm>
#include <cmath>

namespace musian {

TempoMap::TempoMap(int sampleRate, double baseBpm, std::vector<Point> points)
    : sr_(sampleRate), base_(baseBpm), pts_(std::move(points)) {
  frameAt_.resize(pts_.size());
  double f = pts_.empty() ? 0.0 : pts_[0].tick * framesPerTick(pts_[0].bpm);
  for (size_t i = 0; i < pts_.size(); ++i) {
    if (i > 0) f += segFrames(i - 1, pts_[i].tick);
    frameAt_[i] = f;
  }
}

double TempoMap::segFrames(size_t i, double t) const {
  const Point& p = pts_[i];
  const double dt = t - p.tick;
  if (p.curve == kStep || i + 1 >= pts_.size()) return dt * framesPerTick(p.bpm);
  const Point& q = pts_[i + 1];
  const double span = q.tick - p.tick;
  if (!(span > 0.0) || q.bpm == p.bpm) return dt * framesPerTick(p.bpm);
  // bpm(t) = b0 + k dt; frames = 60 sr / PPQ * integral dt / bpm.
  const double k = (q.bpm - p.bpm) / span;
  return 60.0 * sr_ / kPpq / k * std::log((p.bpm + k * dt) / p.bpm);
}

double TempoMap::tickToFrame(double tick) const {
  if (pts_.empty()) return tick * framesPerTick(base_);
  if (tick <= pts_[0].tick) return tick * framesPerTick(pts_[0].bpm);
  // Last point with tick <= t.
  auto it = std::upper_bound(pts_.begin(), pts_.end(), tick, [](double t, const Point& p) { return t < p.tick; });
  const size_t i = static_cast<size_t>(it - pts_.begin()) - 1;
  return frameAt_[i] + segFrames(i, tick);
}

double TempoMap::frameToTick(double frame) const {
  if (pts_.empty()) return frame / framesPerTick(base_);
  if (frame <= frameAt_[0]) return frame / framesPerTick(pts_[0].bpm);
  auto it = std::upper_bound(frameAt_.begin(), frameAt_.end(), frame);
  size_t i = static_cast<size_t>(it - frameAt_.begin()) - 1;
  // Coincident points: use the last one at this frame.
  const Point& p = pts_[i];
  const double df = frame - frameAt_[i];
  if (p.curve == kStep || i + 1 >= pts_.size()) return p.tick + df / framesPerTick(p.bpm);
  const Point& q = pts_[i + 1];
  const double span = q.tick - p.tick;
  if (!(span > 0.0) || q.bpm == p.bpm) return p.tick + df / framesPerTick(p.bpm);
  const double k = (q.bpm - p.bpm) / span;
  const double bt = p.bpm * std::exp(df * k * kPpq / (60.0 * sr_));
  return p.tick + (bt - p.bpm) / k;
}

double TempoMap::bpmAtTick(double tick) const {
  if (pts_.empty()) return base_;
  if (tick <= pts_[0].tick) return pts_[0].bpm;
  auto it = std::upper_bound(pts_.begin(), pts_.end(), tick, [](double t, const Point& p) { return t < p.tick; });
  const size_t i = static_cast<size_t>(it - pts_.begin()) - 1;
  const Point& p = pts_[i];
  if (p.curve == kStep || i + 1 >= pts_.size()) return p.bpm;
  const Point& q = pts_[i + 1];
  const double span = q.tick - p.tick;
  if (!(span > 0.0)) return p.bpm;
  return p.bpm + (q.bpm - p.bpm) * (tick - p.tick) / span;
}

TimeSigMap::TimeSigMap(std::vector<Sig> sigs) {
  if (sigs.empty()) return;
  segs_.clear();
  if (sigs[0].tick > 0) segs_.push_back({0, 4, 4});
  for (const Sig& s : sigs) {
    if (!segs_.empty() && segs_.back().tick == s.tick) segs_.back() = s;  // later wins
    else segs_.push_back(s);
  }
  build();
}

void TimeSigMap::build() {
  firstBar_.assign(segs_.size(), 0);
  for (size_t i = 1; i < segs_.size(); ++i) {
    const Sig& p = segs_[i - 1];
    const int64_t bar = beatTicks(p) * p.num;
    const int64_t len = segs_[i].tick - p.tick;
    firstBar_[i] = firstBar_[i - 1] + (len + bar - 1) / bar;  // a partial bar counts as one
  }
}

bool TimeSigMap::isDefault() const { return segs_.size() == 1 && segs_[0].num == 4 && segs_[0].den == 4; }

size_t TimeSigMap::segmentAt(int64_t tick) const {
  auto it = std::upper_bound(segs_.begin(), segs_.end(), tick, [](int64_t t, const Sig& s) { return t < s.tick; });
  return it == segs_.begin() ? 0 : static_cast<size_t>(it - segs_.begin()) - 1;
}

int64_t TimeSigMap::barAtTick(int64_t tick) const {
  if (tick < 0) tick = 0;
  const size_t i = segmentAt(tick);
  return firstBar_[i] + (tick - segs_[i].tick) / (beatTicks(segs_[i]) * segs_[i].num);
}

int64_t TimeSigMap::barStartTick(int64_t bar) const {
  size_t i = 0;
  while (i + 1 < segs_.size() && firstBar_[i + 1] <= bar) ++i;
  return segs_[i].tick + (bar - firstBar_[i]) * beatTicks(segs_[i]) * segs_[i].num;
}

}  // namespace musian
