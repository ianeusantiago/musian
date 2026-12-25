import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'automation.dart';
import 'hint.dart';
import 'history.dart';
import 'note_recording.dart';
import 'project_state.dart';

const kAutomationInSongHint = 'A automação é gravada no modo SONG';

/// Largest error of the points kept from a recorded move.
const kThinError = .005;

/// The moves of one control during a recording: values at song ticks.
class RecordedMoves {
  RecordedMoves(this.name, this.before);
  final String name;

  /// Its value when it was first touched.
  final double before;
  final _passes = <List<(double, double)>>[];

  void add(double tick, double value) {
    if (_passes.isEmpty || tick < _passes.last.last.$1) _passes.add([]);
    final p = _passes.last;
    if (p.isNotEmpty) {
      if (p.last.$1 == tick) p.removeLast();
      // It stood still until just now.
      if (p.isNotEmpty && tick - p.last.$1 > 12) p.add((tick - 1, p.last.$2));
    }
    p.add((tick, value));
  }

  /// All passes in one line; a later one takes the place of an earlier one
  /// where it moved.
  List<(double, double)> get line {
    var out = <(double, double)>[];
    for (final p in _passes) {
      final (a, b) = (p.first.$1, p.last.$1);
      if (out.isEmpty || a > out.last.$1 || b < out.first.$1) {
        out = [...out, ...p]..sort((x, y) => x.$1.compareTo(y.$1));
        continue;
      }
      final into = _at(out, a), back = _at(out, b);
      out = [
        for (final x in out) if (x.$1 < a - 1) x,
        if (a - 1 >= out.first.$1) (a - 1, into),
        ...p,
        if (b + 1 <= out.last.$1) (b + 1, back),
        for (final x in out) if (x.$1 > b + 1) x,
      ];
    }
    return out;
  }

  static double _at(List<(double, double)> l, double tick) {
    for (var i = 1; i < l.length; i++) {
      final (a, b) = (l[i - 1], l[i]);
      if (tick < b.$1) return tick <= a.$1 ? a.$2 : a.$2 + (b.$2 - a.$2) * (tick - a.$1) / (b.$1 - a.$1);
    }
    return l.last.$2;
  }
}

/// The fewest of [ps] (by growing tick) that straight lines join within [error]
/// of all of them.
List<(double, double)> thinned(List<(double, double)> ps, double error) {
  if (ps.length < 3) return ps;
  final keep = {0, ps.length - 1};
  final todo = [(0, ps.length - 1)];
  while (todo.isNotEmpty) {
    final (i, j) = todo.removeLast();
    final (a, b) = (ps[i], ps[j]);
    var worst = error, at = -1;
    for (var k = i + 1; k < j; k++) {
      final x = (ps[k].$1 - a.$1) / (b.$1 - a.$1);
      final d = (a.$2 + (b.$2 - a.$2) * x - ps[k].$2).abs();
      if (d > worst) (worst, at) = (d, k);
    }
    if (at < 0) continue;
    keep.add(at);
    todo
      ..add((i, at))
      ..add((at, j));
  }
  return [for (final k in keep.toList()..sort()) ps[k]];
}

/// Hears every control moved (by mouse or controller) and, in a recording with
/// "Automação" on, turns the moves into automation.
class AutomationRecorder {
  AutomationRecorder(this._ref);
  final Ref _ref;
  NoteTake? _told;

  Automations get _autos => _ref.read(automationsProvider.notifier);
  ProjectState get _project => _ref.read(projectProvider.notifier);

  /// The control of [t] went from [before] to [value] at song [tick] (default:
  /// now).
  void moved(AutoTarget t, String name, double before, double value, {double? tick}) {
    final take = _ref.read(noteRecordingProvider.notifier).automationTake;
    if (take == null) return;
    if (!_ref.read(projectProvider).songMode) {
      if (!identical(_told, take)) {
        _told = take;
        // Knobs report while they are built.
        Future.microtask(() {
          if (_ref.mounted) _ref.read(hintProvider.notifier).show(kAutomationInSongHint);
        });
      }
      return;
    }
    (take.moves[t] ??= RecordedMoves(name, before)).add(tick ?? _project.playedTick, value);
  }

  /// The edits that put [moves] on the Playlist; the recording began at [start].
  List<EditCommand> commands(Map<AutoTarget, RecordedMoves> moves, double start) {
    final out = <EditCommand>[];
    for (final MapEntry(key: saved, value: m) in moves.entries) {
      var target = saved;
      if (saved.onChannel) {
        final id = _autos.liveChannel == null ? saved.a : _autos.liveChannel!(saved.a);
        if (id == null) continue;
        target = saved.withA(id);
      }
      final line = m.line;
      final own = [
        for (final c in _project.allClips)
          if (c.isAutomation && !c.muted && _autos.byId(c.automation)?.target == target) c,
      ];
      final from = line.first.$1, to = math.max(line.last.$1, from + 1);
      if (!own.any((c) => c.ticks!.start < to && c.ticks!.start + c.ticks!.length > from)) {
        // As it was from the start of the recording on, unless something is there.
        final a = own.fold(math.min(start, from),
            (x, c) => c.ticks!.start + c.ticks!.length <= from ? math.max(x, (c.ticks!.start + c.ticks!.length).toDouble()) : x);
        final lead = [
          if (a < from) (a, m.before),
          if (a < from - 1) (from - 1, m.before),
          ...line,
        ];
        out.add(_clip(target, m.name, lead, a, to));
        continue;
      }
      // The clip on top plays: its curve changes where the control was moved.
      var rest = [(from, to)];
      final edits = <int, List<AutoPoint>>{};
      for (final c in own) {
        final g = c.ticks!;
        final next = <(double, double)>[];
        for (final (a, b) in rest) {
          final x = math.max(a, g.start.toDouble()), y = math.min(b, (g.start + g.length).toDouble());
          if (y <= x) {
            next.add((a, b));
            continue;
          }
          final shift = (g.offset - g.start).toDouble();
          edits[c.automation] = _patched(edits[c.automation] ?? _autos.byId(c.automation)!.points,
              [for (final p in _cut(line, x, y)) (p.$1 + shift, p.$2)]);
          if (x > a) next.add((a, x));
          if (b > y) next.add((y, b));
        }
        rest = next;
      }
      for (final e in edits.entries) {
        out.add(_autos.pointsCommand(e.key, e.value, 'Gravar'));
      }
      for (final (a, b) in rest) {
        if (b - a >= 1) out.add(_clip(target, m.name, _cut(line, a, b), a, b));
      }
    }
    return out;
  }

  static List<(double, double)> _cut(List<(double, double)> l, double a, double b) => [
        (a, RecordedMoves._at(l, a)),
        for (final p in l) if (p.$1 > a && p.$1 < b) p,
        (b, RecordedMoves._at(l, b)),
      ];

  CreateAutomationClipCommand _clip(
      AutoTarget t, String name, List<(double, double)> line, double from, double to) {
    final a = math.max(0, from.floor()), length = math.max(1, to.ceil() - a);
    final ps = [for (final p in thinned(line, kThinError)) AutoPoint(math.max(0, p.$1 - a), p.$2)];
    if (ps.length == 1) ps.add(AutoPoint(length.toDouble(), ps.first.v));
    return CreateAutomationClipCommand(_autos, t, name, ps.first.v,
        at: (start: a, length: length, offset: 0), points: ps);
  }

  /// [old] with [line] in place of what was between its ends.
  static List<AutoPoint> _patched(List<AutoPoint> old, List<(double, double)> line) {
    final (a, b) = (line.first.$1, line.last.$1);
    final tail = old.lastWhere((p) => p.t <= b, orElse: () => old.first);
    return [
      for (final p in old) if (p.t < a) p,
      if (a > 0) AutoPoint(a, evalPoints(old, a)),
      for (final p in thinned(line, kThinError)) AutoPoint(p.$1, p.$2),
      AutoPoint(b, evalPoints(old, b), tension: tail.type == CurveType.hold ? 0 : tail.tension, type: tail.type),
      for (final p in old) if (p.t > b) p,
    ];
  }
}

final automationRecorderProvider = Provider<AutomationRecorder>(AutomationRecorder.new);
