/// Pure Piano Roll note tools (FL Tools menu). Every tool takes the pattern's
/// notes and the selected ids (empty = all notes) and returns the new list,
/// sorted with [sortedNotes]. When there is nothing to act on, the input list
/// instance itself is returned (callers record no undo step). New notes take
/// ids from [IdAlloc] (default [newNoteId]; ids are never reused). Results are
/// sanitized: start ≥ 0, length ≥ 1, pitch 0–127, velocity 0–1; muted and the
/// plan-20 note properties are kept (copies carry them; glue keeps the first
/// note's). Slide notes are left unchanged by [strum] and [arpeggiate].
/// Ticks at PPQ 96, step 24. Random tools use `Random(seed)` (deterministic).
library;

import 'dart:math' as math;

import 'music_theory.dart';
import 'notes.dart';

typedef IdAlloc = int Function();

const kPpq = 96;

NoteModel _clean(NoteModel n) => n.copyWith(
      start: math.max(0, n.start),
      length: math.max(1, n.length),
      pitch: n.pitch.clamp(0, kMaxPitch),
      velocity: n.velocity.clamp(0.0, 1.0),
    );

Set<int> _targets(List<NoteModel> notes, Set<int> sel) {
  if (sel.isEmpty) return {for (final n in notes) n.id};
  return {for (final n in notes) if (sel.contains(n.id)) n.id};
}

/// Sorted, sanitized result; the input instance itself when content is unchanged.
List<NoteModel> _finish(List<NoteModel> notes, Iterable<NoteModel> ns) {
  final out = sortedNotes(ns.map(_clean));
  final a = sortedNotes(notes);
  if (a.length != out.length) return out;
  for (var i = 0; i < a.length; i++) {
    if (!a[i].sameAs(out[i])) return out;
  }
  return notes;
}

/// Maps targeted notes one-to-one; others unchanged.
List<NoteModel> _mapTargets(List<NoteModel> notes, Set<int> sel, NoteModel Function(NoteModel) f) {
  final t = _targets(notes, sel);
  if (t.isEmpty) return notes;
  return _finish(notes, [for (final n in notes) t.contains(n.id) ? f(n) : n]);
}

/// Targeted notes grouped by start (chords), groups in time order.
List<List<NoteModel>> _chords(List<NoteModel> ns) {
  final m = <int, List<NoteModel>>{};
  for (final n in ns) {
    (m[n.start] ??= []).add(n);
  }
  final keys = m.keys.toList()..sort();
  return [for (final k in keys) m[k]!..sort((a, b) => a.pitch.compareTo(b.pitch))];
}

// ---------------------------------------------------------------- Quantize

/// Defaults: grid 1 step (24), start and length strength 100%, not start-only.
class QuantizeParams {
  const QuantizeParams({this.gridTicks = kStepTicks, this.startStrength = 1, this.lengthStrength = 1, this.startOnly = false});
  final int gridTicks; // toolbar snap ticks
  final double startStrength; // 0..1
  final double lengthStrength; // 0..1
  final bool startOnly;
}

List<NoteModel> quantize(List<NoteModel> notes, Set<int> selected, QuantizeParams p) {
  final g = math.max(1, p.gridTicks);
  return _mapTargets(notes, selected, (n) {
    final qs = (n.start / g).round() * g;
    final start = n.start + ((qs - n.start) * p.startStrength.clamp(0.0, 1.0)).round();
    var length = n.length;
    if (!p.startOnly) {
      final ql = math.max(g, (n.length / g).round() * g);
      length = n.length + ((ql - n.length) * p.lengthStrength.clamp(0.0, 1.0)).round();
    }
    return n.copyWith(start: start, length: length);
  });
}

// ---------------------------------------------------------------- Chop

/// Default piece: 1 step (24). [presets] = FL chop patterns in ticks.
class ChopParams {
  const ChopParams({this.pieceTicks = kStepTicks});
  final int pieceTicks;
  static const presets = {'1/2': 192, '1/4': 96, '1/8': 48, '1/16': 24, '1/8 T': 32, '1/16 T': 16};
}

List<NoteModel> chop(List<NoteModel> notes, Set<int> selected, ChopParams p, {IdAlloc newId = newNoteId}) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final piece = math.max(1, p.pieceTicks);
  final out = <NoteModel>[];
  for (final n in notes) {
    if (!t.contains(n.id) || n.length <= piece) {
      out.add(n);
      continue;
    }
    for (var s = n.start; s < n.end; s += piece) {
      out.add(n.copyWith(id: s == n.start ? n.id : newId(), start: s, length: math.min(piece, n.end - s)));
    }
  }
  return _finish(notes, out);
}

// ---------------------------------------------------------------- Glue

/// Merges targeted notes of the same pitch that touch or overlap; keeps the
/// first note's id, velocity and muted state.
List<NoteModel> glue(List<NoteModel> notes, Set<int> selected) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final byPitch = <int, List<NoteModel>>{};
  final out = <NoteModel>[];
  for (final n in notes) {
    t.contains(n.id) ? (byPitch[n.pitch] ??= []).add(n) : out.add(n);
  }
  for (final group in byPitch.values) {
    group.sort((a, b) => a.start.compareTo(b.start));
    var cur = group.first;
    for (final n in group.skip(1)) {
      if (n.start <= cur.end) {
        cur = cur.copyWith(length: math.max(cur.end, n.end) - cur.start);
      } else {
        out.add(cur);
        cur = n;
      }
    }
    out.add(cur);
  }
  return _finish(notes, out);
}

// ---------------------------------------------------------------- Articulate

enum ArticulateMode { legato, fraction, staccato }

/// Defaults: legato; fraction 1.0 (range 0.1..2.0). Staccato = 25%.
class ArticulateParams {
  const ArticulateParams({this.mode = ArticulateMode.legato, this.fraction = 1});
  final ArticulateMode mode;
  final double fraction;
}

/// Legato: length until the next later note start in the pattern (any
/// pitch); the last note keeps its length. Never changes pitch.
List<NoteModel> articulate(List<NoteModel> notes, Set<int> selected, ArticulateParams p) {
  final starts = {for (final n in notes) n.start}.toList()..sort();
  return _mapTargets(notes, selected, (n) {
    switch (p.mode) {
      case ArticulateMode.legato:
        final next = starts.firstWhere((s) => s > n.start, orElse: () => -1);
        return next < 0 ? n : n.copyWith(length: next - n.start);
      case ArticulateMode.fraction:
        return n.copyWith(length: (n.length * p.fraction.clamp(0.1, 2.0)).round());
      case ArticulateMode.staccato:
        return n.copyWith(length: (n.length * 0.25).round());
    }
  });
}

// ---------------------------------------------------------------- Strum

enum StrumDirection { up, down, alternate }

/// Defaults: 0.5 step per member, up, curve 0. Member i (0 = first played)
/// starts at start + round(i·timeSteps·step) (at most end − 1), end kept; velocity × (1 − c·t)
/// for c ≥ 0 or × (1 − |c|·(1 − t)) for c < 0, t = i/(n−1).
/// Strum velocity floor (members never go silent).
const kStrumMinVelocity = 0.01;

class StrumParams {
  const StrumParams({this.timeSteps = 0.5, this.direction = StrumDirection.up, this.velocityCurve = 0});
  final double timeSteps; // 0..1
  final StrumDirection direction;
  final double velocityCurve; // -1..1
}

List<NoteModel> strum(List<NoteModel> notes, Set<int> selected, StrumParams p, {int stepTicks = kStepTicks}) {
  final t = _targets(notes, selected)..removeWhere((id) => notes.any((n) => n.id == id && n.slide));
  if (t.isEmpty) return notes;
  final out = [for (final n in notes) if (!t.contains(n.id)) n];
  final c = p.velocityCurve.clamp(-1.0, 1.0);
  final groups = _chords([for (final n in notes) if (t.contains(n.id)) n]);
  for (var g = 0; g < groups.length; g++) {
    final down = p.direction == StrumDirection.down || (p.direction == StrumDirection.alternate && g.isOdd);
    final m = down ? groups[g].reversed.toList() : groups[g];
    for (var i = 0; i < m.length; i++) {
      final n = m[i];
      final off = (i * p.timeSteps.clamp(0.0, 1.0) * stepTicks).round();
      final tt = m.length > 1 ? i / (m.length - 1) : 0.0;
      final f = c >= 0 ? 1 - c * tt : 1 + c * (1 - tt);
      final s = math.min(n.start + off, n.end - 1); // end never moves
      out.add(n.copyWith(start: s, length: n.end - s, velocity: math.max(kStrumMinVelocity, n.velocity * f)));
    }
  }
  return _finish(notes, out);
}

// ---------------------------------------------------------------- Arpeggiate

enum ArpPattern { up, down, upDown, random }

/// Defaults: rate 1/16 (24 ticks; range 12..192 = 1/32..1/2 bar), up,
/// gate 1.0 (0.1..1), 1 octave (1..4), seed 0.
class ArpParams {
  const ArpParams({this.rateTicks = kStepTicks, this.pattern = ArpPattern.up, this.gate = 1, this.octaves = 1, this.seed = 0});
  final int rateTicks;
  final ArpPattern pattern;
  final double gate;
  final int octaves;
  final int seed;
}

/// Chords (≥ 2 notes sharing a start) become a sequence over the chord's
/// longest length; never past that end. Single notes untouched.
List<NoteModel> arpeggiate(List<NoteModel> notes, Set<int> selected, ArpParams p, {IdAlloc newId = newNoteId}) {
  final t = _targets(notes, selected)..removeWhere((id) => notes.any((n) => n.id == id && n.slide));
  if (t.isEmpty) return notes;
  final rnd = math.Random(p.seed);
  final rate = math.max(1, p.rateTicks);
  final out = [for (final n in notes) if (!t.contains(n.id)) n];
  for (final g in _chords([for (final n in notes) if (t.contains(n.id)) n])) {
    if (g.length < 2) {
      out.addAll(g);
      continue;
    }
    final seq = [
      for (var o = 0; o < p.octaves.clamp(1, 4); o++)
        for (final n in g)
          if (n.pitch + 12 * o <= kMaxPitch) n.copyWith(pitch: n.pitch + 12 * o),
    ];
    final order = switch (p.pattern) {
      ArpPattern.up || ArpPattern.random => seq,
      ArpPattern.down => seq.reversed.toList(),
      ArpPattern.upDown => [...seq, ...seq.reversed.skip(1).take(math.max(0, seq.length - 2))],
    };
    final start = g.first.start;
    final end = start + g.map((n) => n.length).reduce(math.max);
    final len = math.max(1, (rate * p.gate.clamp(0.1, 1.0)).round());
    var i = 0;
    for (var s = start; s < end; s += rate, i++) {
      final src = p.pattern == ArpPattern.random ? order[rnd.nextInt(order.length)] : order[i % order.length];
      out.add(src.copyWith(id: newId(), start: s, length: math.min(len, end - s)));
    }
  }
  return _finish(notes, out);
}

// ---------------------------------------------------------------- Flam

/// Defaults: 6 ticks before (1..48), velocity × 0.5 (0.1..1).
class FlamParams {
  const FlamParams({this.offsetTicks = 6, this.velocityFactor = 0.5});
  final int offsetTicks;
  final double velocityFactor;
}

/// Adds a copy ending at each note's start; notes whose flam would start < 0 are skipped.
List<NoteModel> flam(List<NoteModel> notes, Set<int> selected, FlamParams p, {IdAlloc newId = newNoteId}) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final off = p.offsetTicks.clamp(1, 48);
  return _finish(notes, [
    ...notes,
    for (final n in notes)
      if (t.contains(n.id) && n.start - off >= 0)
        n.copyWith(
          id: newId(),
          start: n.start - off,
          length: off,
          velocity: n.velocity * p.velocityFactor.clamp(0.1, 1.0),
        ),
  ]);
}

// ---------------------------------------------------------------- Claw machine

/// Defaults: every 2nd slice of 1 step. Slices start at the targets' first
/// start; removed time is cut out of targeted notes (a note fully inside a
/// removed slice is deleted, a crossing note shrinks) and the gaps close.
class ClawParams {
  const ClawParams({this.everyN = 2, this.sliceSteps = 1});
  final int everyN;
  final int sliceSteps;
}

List<NoteModel> claw(List<NoteModel> notes, Set<int> selected, ClawParams p, {int stepTicks = kStepTicks}) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final every = math.max(1, p.everyN);
  final slice = math.max(1, p.sliceSteps * stepTicks);
  final origin = notes.where((n) => t.contains(n.id)).map((n) => n.start).reduce(math.min);
  // Removed time in [origin, x): slices k with (k + 1) % every == 0.
  int removed(int x) {
    final d = math.max(0, x - origin);
    final full = d ~/ slice;
    return (full + 1) ~/ every * slice - ((full + 1) % every == 0 ? slice - d % slice : 0);
  }
  final out = <NoteModel>[];
  for (final n in notes) {
    if (!t.contains(n.id)) {
      out.add(n);
      continue;
    }
    final s = n.start - removed(n.start), e = n.end - removed(n.end);
    if (e > s) out.add(n.copyWith(start: s, length: e - s));
  }
  return _finish(notes, out);
}

// ---------------------------------------------------------------- Limit

/// Defaults: C4..C6 (48..72), no scale (root 0, major when enabled).
class LimitParams {
  const LimitParams({this.low = 48, this.high = 72, this.inScale = false, this.root = 0, this.scale = Scale.major});
  final int low;
  final int high;
  final bool inScale;
  final int root;
  final Scale scale;
}

List<NoteModel> limit(List<NoteModel> notes, Set<int> selected, LimitParams p) {
  final lo = math.min(p.low, p.high).clamp(0, kMaxPitch);
  final hi = math.max(p.low, p.high).clamp(0, kMaxPitch);
  return _mapTargets(notes, selected, (n) {
    var x = n.pitch;
    while (x < lo && x + 12 <= hi) {
      x += 12;
    }
    while (x > hi && x - 12 >= lo) {
      x -= 12;
    }
    x = x.clamp(lo, hi);
    if (p.inScale) {
      // Nearest in-scale pitch inside [lo, hi] (ties down); none → clamped x.
      int? best;
      for (var c = lo; c <= hi; c++) {
        if (inScale(c, p.root, p.scale) && (best == null || (c - x).abs() < (best - x).abs())) best = c;
      }
      x = best ?? x;
    }
    return n.copyWith(pitch: x);
  });
}

// ---------------------------------------------------------------- Flip

enum FlipAxis { horizontal, vertical }

/// Defaults: horizontal. Vertical mirrors around the targets' pitch center
/// (min + max − p) or around [pivot] (2·pivot − p), clamped 0–127.
class FlipParams {
  const FlipParams({this.axis = FlipAxis.horizontal, this.pivot});
  final FlipAxis axis;
  final int? pivot;
}

List<NoteModel> flip(List<NoteModel> notes, Set<int> selected, FlipParams p) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final sel = notes.where((n) => t.contains(n.id));
  final s0 = sel.map((n) => n.start).reduce(math.min);
  final e0 = sel.map((n) => n.end).reduce(math.max);
  final pLo = sel.map((n) => n.pitch).reduce(math.min);
  final pHi = sel.map((n) => n.pitch).reduce(math.max);
  return _mapTargets(notes, selected, (n) => p.axis == FlipAxis.horizontal
      ? n.copyWith(start: s0 + e0 - n.end)
      : n.copyWith(pitch: p.pivot == null ? pLo + pHi - n.pitch : 2 * p.pivot! - n.pitch));
}

// ---------------------------------------------------------------- Randomize

enum RandomizeMode { generate, vary }

/// Defaults: generate, seed 0, density 50%, pitch C4..C5 (60..72), no scale,
/// length 1..1 steps, velocity 0.5..1; vary: velocity ±0.2, start ±0 ticks.
class RandomizeParams {
  const RandomizeParams({
    this.mode = RandomizeMode.generate,
    this.seed = 0,
    this.density = 0.5,
    this.lowPitch = 60,
    this.highPitch = 72,
    this.scaleOnly = false,
    this.root = 0,
    this.scale = Scale.major,
    this.minLengthSteps = 1,
    this.maxLengthSteps = 1,
    this.minVelocity = 0.5,
    this.maxVelocity = 1,
    this.velocityVariation = 0.2,
    this.startVariationTicks = 0,
  });
  final RandomizeMode mode;
  final int seed;
  final double density;
  final int lowPitch, highPitch;
  final bool scaleOnly;
  final int root;
  final Scale scale;
  final int minLengthSteps, maxLengthSteps;
  final double minVelocity, maxVelocity;
  final double velocityVariation;
  final int startVariationTicks;
}

/// Generate: one chance per step in the targets' span (1 bar from 0 when the
/// pattern is empty); existing notes kept. Vary: jitters targeted notes.
List<NoteModel> randomize(List<NoteModel> notes, Set<int> selected, RandomizeParams p,
    {int ppq = kPpq, int stepTicks = kStepTicks, IdAlloc newId = newNoteId}) {
  final rnd = math.Random(p.seed);
  final t = _targets(notes, selected);
  if (p.mode == RandomizeMode.vary) {
    if (t.isEmpty) return notes;
    return _finish(notes, [
      for (final n in sortedNotes(notes))
        t.contains(n.id)
            ? n.copyWith(
                velocity: n.velocity + (rnd.nextDouble() * 2 - 1) * p.velocityVariation,
                start: n.start + (p.startVariationTicks > 0 ? rnd.nextInt(2 * p.startVariationTicks + 1) - p.startVariationTicks : 0))
            : n,
    ]);
  }
  final sel = notes.where((n) => t.contains(n.id));
  final s0 = sel.isEmpty ? 0 : sel.map((n) => n.start).reduce(math.min);
  final e0 = sel.isEmpty ? 4 * ppq : sel.map((n) => n.end).reduce(math.max);
  final lo = math.min(p.lowPitch, p.highPitch).clamp(0, kMaxPitch);
  final hi = math.max(p.lowPitch, p.highPitch).clamp(0, kMaxPitch);
  final pitches = [for (var x = lo; x <= hi; x++) if (!p.scaleOnly || inScale(x, p.root, p.scale)) x];
  if (pitches.isEmpty) return notes;
  final lMin = math.max(1, math.min(p.minLengthSteps, p.maxLengthSteps));
  final lMax = math.max(lMin, math.max(p.minLengthSteps, p.maxLengthSteps));
  final vMin = math.min(p.minVelocity, p.maxVelocity), vMax = math.max(p.minVelocity, p.maxVelocity);
  final added = <NoteModel>[];
  for (var s = s0; s < e0; s += stepTicks) {
    if (rnd.nextDouble() >= p.density) continue;
    added.add(NoteModel(
      id: newId(),
      start: s,
      length: (lMin + rnd.nextInt(lMax - lMin + 1)) * stepTicks,
      pitch: pitches[rnd.nextInt(pitches.length)],
      velocity: vMin + rnd.nextDouble() * (vMax - vMin),
    ));
  }
  if (added.isEmpty) return notes;
  return _finish(notes, [...notes, ...added]);
}

// ---------------------------------------------------------------- Scale levels

/// Defaults: factor 1 (0..2), center 0.5 (0..1), offset 0 (−1..1).
/// v' = clamp(center + (v − center)·factor + offset).
class ScaleLevelsParams {
  const ScaleLevelsParams({this.factor = 1, this.center = 0.5, this.offset = 0});
  final double factor, center, offset;
}

List<NoteModel> scaleLevels(List<NoteModel> notes, Set<int> selected, ScaleLevelsParams p) =>
    _mapTargets(notes, selected, (n) => n.copyWith(velocity: p.center + (n.velocity - p.center) * p.factor + p.offset));

// ---------------------------------------------------------------- LFO

enum LfoWave { sine, triangle, square, saw }

/// Defaults: sine, period 4 steps, amount 0.5, offset 0.5, phase 0 (0..1).
/// v = clamp(offset + amount·w(phase + (start − firstStart)/period)), w ∈ [−1, 1]:
/// sine sin 2πf; triangle 1 − 4|f − ½|; square f < ½ ? 1 : −1; saw 2f − 1.
class LfoParams {
  const LfoParams({this.wave = LfoWave.sine, this.periodSteps = 4, this.amount = 0.5, this.offset = 0.5, this.phase = 0});
  final LfoWave wave;
  final double periodSteps, amount, offset, phase;
}

List<NoteModel> lfo(List<NoteModel> notes, Set<int> selected, LfoParams p, {int stepTicks = kStepTicks}) {
  final t = _targets(notes, selected);
  if (t.isEmpty) return notes;
  final s0 = notes.where((n) => t.contains(n.id)).map((n) => n.start).reduce(math.min);
  final period = math.max(1e-9, p.periodSteps * stepTicks);
  return _mapTargets(notes, selected, (n) {
    final x = p.phase + (n.start - s0) / period;
    final f = x - x.floorToDouble();
    final w = switch (p.wave) {
      LfoWave.sine => math.sin(2 * math.pi * f),
      LfoWave.triangle => 1 - 4 * (f - 0.5).abs(),
      LfoWave.square => f < 0.5 ? 1.0 : -1.0,
      LfoWave.saw => 2 * f - 1,
    };
    return n.copyWith(velocity: p.offset + p.amount * w);
  });
}
