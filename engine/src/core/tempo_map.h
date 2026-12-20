#pragma once

#include <cstdint>
#include <vector>

namespace musian {

// Tick <-> frame conversion through tempo points (PPQ 96). Immutable once
// built; all queries are allocation-free (binary search over prefix-integrated
// segments), safe on the audio thread. Before the first point its tempo holds;
// after the last point its tempo holds. A point's curve shapes the segment that
// starts at it: kLinear ramps bpm linearly in ticks to the next point, kStep
// holds it. No points = constant base bpm.
class TempoMap {
 public:
  static constexpr int kPpq = 96;
  enum Curve : int { kLinear = 0, kStep = 1 };
  struct Point {
    double tick;
    double bpm;
    int curve;
  };
  TempoMap(int sampleRate, double baseBpm, std::vector<Point> points = {});

  double tickToFrame(double tick) const;
  double frameToTick(double frame) const;
  double bpmAtTick(double tick) const;
  bool constant() const { return pts_.empty(); }

 private:
  double framesPerTick(double bpm) const { return 60.0 * sr_ / (bpm * kPpq); }
  // Frames from segment start (tick t0, bpm b0, slope to b1 at t1) to tick t.
  double segFrames(size_t i, double t) const;
  int sr_;
  double base_;
  std::vector<Point> pts_;
  std::vector<double> frameAt_;  // frame of each point
};

// Time signatures (tick, numerator, denominator). Each change restarts bar
// counting at its tick. Empty = 4/4 from 0.
class TimeSigMap {
 public:
  struct Sig {
    int64_t tick;
    int num;
    int den;
  };
  TimeSigMap() = default;
  explicit TimeSigMap(std::vector<Sig> sigs);
  bool isDefault() const;
  int64_t barAtTick(int64_t tick) const;
  int64_t barStartTick(int64_t bar) const;
  // Index of the signature segment containing tick (segments with an implicit
  // 4/4 from 0 if the first change is later).
  size_t segmentAt(int64_t tick) const;
  size_t segments() const { return segs_.size(); }
  const Sig& segment(size_t i) const { return segs_[i]; }
  int64_t segmentFirstBar(size_t i) const { return firstBar_[i]; }
  static int64_t beatTicks(const Sig& s) { return 4 * TempoMap::kPpq / s.den; }

 private:
  void build();
  std::vector<Sig> segs_{{0, 4, 4}};
  std::vector<int64_t> firstBar_{0};
};

}  // namespace musian
