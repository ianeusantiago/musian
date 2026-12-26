#pragma once

#include <atomic>
#include <cstdint>
#include <memory>
#include <vector>

namespace musian {

// Automation clips (FL §13.1–13.2). A curve of points (clip-local ticks, PPQ
// 96; value 0..1) drives one parameter while SONG plays.
enum AutoKind : int {
  kAutoChannelVolume = 0,  // a = channel id; value * 1.25 (0..125 %)
  kAutoChannelPan = 1,     // a = channel id; value * 2 - 1
  kAutoChannelPitch = 2,   // a = channel id; (value * 2 - 1) * 200 cents
  kAutoInsertVolume = 3,   // a = insert 0..64 (0 = Master insert); value * 1.25
  kAutoInsertPan = 4,      // a = insert 0..64; value * 2 - 1
  kAutoFxParam = 5,        // a = insert, b = slot 0..9, c = param; value as is
  kAutoSynthParam = 6,     // a = synth channel id, b = param; value as is
  kAutoMasterVolume = 7,   // master output volume 0..1; value as is
  kAutoChannelModX = 8,    // a = sampler channel id; INS Mod X (cutoff) 0..1, value as is
  kAutoChannelModY = 9,    // a = sampler channel id; INS Mod Y (resonance) 0..1, value as is
  kAutoChannelLevelPan = 10,   // a = channel id; Misc level pan offset, value * 2 - 1
  kAutoChannelLevelVol = 11,   // a = channel id; Misc level volume factor, value * 2 (0..2)
  kAutoChannelLevelModX = 12,  // a = sampler channel id; Misc level Mod X offset, value * 2 - 1
  kAutoChannelLevelModY = 13,  // a = sampler channel id; Misc level Mod Y offset, value * 2 - 1
  kAutoTempo = 14,             // project tempo 10 + v * 512 BPM; no-op here (the app sends musian_set_tempo_map)
  kAutoSendLevel = 15,         // a = source insert, b = destination insert; value * 1.25
  kAutoKindCount,
  kAutoInstrumentParam = 20,   // a = instrument channel id (not the synth), b = param; value as is
};

enum CurveType : int {
  kCurveSingle = 0,
  kCurveDouble,
  kCurveHold,
  kCurveStairs,
  kCurveSmoothStairs,
  kCurvePulse,
  kCurveWave,
  kCurveHalfSine,
  kCurveCount
};

struct AutoTarget {
  int kind = 0, a = 0, b = 0, c = 0;
  bool operator==(const AutoTarget&) const = default;
};

struct AutoPoint {
  double t = 0;  // clip-local ticks
  float v = 0;   // 0..1
  float tension = 0;  // -1..1, shapes the segment that starts at this point
  int type = kCurveSingle;
};

// Written by the audio thread when it applies a value; read by the control
// thread (musian_automation_value). Shared by every version of an automation.
struct AutoState {
  std::atomic<float> value{-1.f};
  std::atomic<uint64_t> stamp{0};
};

// Immutable once published (shared_ptr<const> in TimelineSnapshot).
struct Automation {
  int id = 0;
  AutoTarget target;
  int slot = 0;  // one per target, small: indexes what is kept for each
  std::vector<AutoPoint> points;  // sorted by t (stable: coincident keep order)
  std::shared_ptr<AutoState> state;
};

// Value of one segment (x = 0..1 within it), clamped to 0..1. Pure.
float evalCurve(int type, float tension, float v0, float v1, float x);
// Curve value at clip-local tick (before the first point: its value; after the
// last: its value). Coincident points: the later one wins at and after the
// time. -1 with no points.
float evalAutomation(const Automation& a, double tick);
// The value the curve arrives at when it is cut at `end` ticks: a jump at the
// end itself does not count. `frame` = length of one frame in ticks (a point
// that close to the end is the end).
float evalAutomationEnd(const Automation& a, double end, double frame);

}  // namespace musian
