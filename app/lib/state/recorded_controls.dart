import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'automation.dart';
import 'controller_links.dart';
import 'history.dart';
import 'project_state.dart';

/// A control moved during a recording.
class RecordedControl {
  RecordedControl._(this._of, this.id, this._read, this._write);
  final RecordedControls _of;

  /// An [AutoTarget] (kept at the control's address) or an id of its own.
  Object id;
  final Object? Function() _read;
  final bool Function(Object) _write;

  /// Its value before the recording.
  Object? _before;

  /// Its value when the recording ended, or as a later step left it.
  Object? _after;
  String name = '';

  /// 0..1 when its first recorded move began.
  double? _lead;

  /// Values (0..1) at song ticks that no gesture can take back any more, and
  /// those of the open gesture.
  final _kept = <(double, double)>[], _open = <(double, double)>[];

  /// It left the project (its channel or effect was removed).
  bool _gone = false;

  /// It is back in the project (see [RecordedControls.takeOut]), at [t].
  void putBack(AutoTarget t) => _of._putBack(this, t);
}

typedef _Part = ({RecordedControl control, Object? before, List<(double, double)> samples});

class _Gesture {
  _Gesture(this.below, this.live);

  /// The undo step it was made after.
  final EditCommand? below;

  /// Of a control that has no steps: when it was last heard.
  DateTime? live;
  final parts = <_Part>[];
}

/// The moves of an automatable control in a recording.
typedef RecordedMoves = ({AutoTarget target, String name, double lead, List<(double, double)> line});

/// Holds the control moves of one recording pass instead of the undo history:
/// they go into the step of the recording. Only the last moves can be undone
/// during the pass.
class RecordedControls implements ControlCapture {
  RecordedControls(this._ref);
  final Ref _ref;
  final _controls = <RecordedControl>[];
  final _gestures = <_Gesture>[];
  bool _frozen = false;

  ControllerLinks get _values => _ref.read(controllerLinksProvider.notifier);

  Object? _now(RecordedControl c) => c.id is AutoTarget ? _values.rawOf(c.id as AutoTarget) : c._read();
  void _set(RecordedControl c, Object v) =>
      c.id is AutoTarget ? _values.writeRaw(c.id as AutoTarget, v as double) : c._write(v);

  RecordedControl? _find(Object id) => _controls.where((c) => c.id == id).firstOrNull;

  _Part _part(ControlPart p) {
    var c = _find(p.id);
    if (c == null) {
      _controls.add(c = RecordedControl._(this, p.id, p.read, p.write).._before = p.before);
    } else if (c._kept.isEmpty && !_gestures.any((g) => g.parts.any((x) => x.control == c))) {
      c._before = p.before; // it was only heard so far
    }
    final samples = [...c._open];
    c._open.clear();
    return (control: c, before: p.before, samples: samples);
  }

  @override
  bool get hasMoves => _gestures.isNotEmpty;

  @override
  void absorb(ControlMove m, EditCommand? below) =>
      _gestures.add(_Gesture(below, null)..parts.addAll([for (final p in m.controls) _part(p)]));

  @override
  void turned(ControlPart p, EditCommand? below) {
    final now = DateTime.now(), last = _gestures.lastOrNull;
    if (last?.live case final t? when last!.below == below && last.parts.single.control.id == p.id &&
        now.difference(t) < const Duration(seconds: 1)) {
      last.live = now;
      final c = last.parts.single.control;
      last.parts.single.samples.addAll(c._open);
      c._open.clear();
      return;
    }
    _gestures.add(_Gesture(below, now)..parts.add(_part(p)));
  }

  /// The control of [t] stands at [value] (0..1) at song [tick]; it was at
  /// [before]. [open]: its gesture goes on, else this is its last move.
  void moved(AutoTarget t, String name, double before, double value, double tick, {required bool open}) {
    var c = _find(t);
    if (c == null) {
      _controls.add(c = RecordedControl._(this, t, () => null, (_) => false).._before = _values.toRaw(t, before));
    }
    c
      ..name = name
      .._lead ??= before;
    final g = open ? null : _gestures.where((g) => g.parts.any((p) => p.control == c)).lastOrNull;
    (g?.parts.firstWhere((p) => p.control == c).samples ?? c._open).add((tick, value));
  }

  @override
  bool undoLast(EditCommand? below) {
    for (final c in _controls) {
      c._open.clear(); // of a drag that was cancelled
    }
    final g = _gestures.lastOrNull;
    final mine = g != null && g.below == below;
    if (mine) {
      _gestures.removeLast();
      for (final p in g.parts) {
        if (p.before case final v? when !p.control._gone) _set(p.control, v);
      }
    }
    for (final c in _controls) {
      if (!_heard(c)) c._lead = null;
    }
    _controls.removeWhere((c) => c._kept.isEmpty && !_gestures.any((g) => g.parts.any((p) => p.control == c)));
    return mine;
  }

  bool _heard(RecordedControl c) => _line(c).isNotEmpty;

  List<(double, double)> _line(RecordedControl c) => [
        ...c._kept,
        for (final g in _gestures)
          for (final p in g.parts)
            if (p.control == c) ...p.samples,
        ...c._open,
      ];

  // ---- other steps during the pass ----

  @override
  Object snapshot([ControlMove? move]) {
    final ids = {if (_frozen && move != null) for (final p in move.controls) p.id};
    return [
      for (final c in _controls)
        (control: c, id: c.id, value: ids.contains(c.id) ? c._after : _now(c), moved: ids.contains(c.id)),
    ];
  }

  @override
  EditCommand? changedSince(Object snapshot, {required bool undo}) {
    final parts = <_Value>[];
    for (final (:control, :id, :value, :moved)
        in snapshot as List<({RecordedControl control, Object id, Object? value, bool moved})>) {
      final now = _controls.contains(control) ? _now(control) : null;
      if (now == value && !moved) continue;
      // Where it is may be the work of a newer pass, which gives its own step.
      final to = _frozen ? control._after : value;
      if (to != null && to != control._before) {
        parts.add((id: id, write: control._write, from: control._before, to: to));
      }
      control._gone = now == null;
      if (now != null) control._before = control._after = now;
      // Its gestures are under that step now; those of a pass that is over
      // stay recorded.
      final forget = undo && !_frozen;
      if (forget) control._kept.clear();
      for (final g in _gestures) {
        for (final p in g.parts) {
          if (p.control == control && !forget) control._kept.addAll(p.samples);
        }
        g.parts.removeWhere((p) => p.control == control);
      }
      _gestures.removeWhere((g) => g.parts.isEmpty);
    }
    return undo || parts.isEmpty ? null : ControlsCommand(_values, parts);
  }

  /// Takes out the controls of the targets matching [test];
  /// [RecordedControl.putBack] gives them their new address.
  List<RecordedControl> takeOut(bool Function(AutoTarget) test) {
    final out = [
      for (final c in _controls)
        if (c.id case final AutoTarget t when test(t)) c,
    ];
    _controls.removeWhere(out.contains);
    return out;
  }

  void _putBack(RecordedControl c, AutoTarget t) {
    if (!_history.captures.contains(this)) return; // the recording has its step
    c.id = t;
    _controls.add(c);
    if (c._gone) {
      c
        .._gone = false
        .._before = _now(c)
        .._after = c._before;
    }
  }

  History get _history => _ref.read(historyProvider.notifier);

  // ---- the end of the pass ----

  /// The pass is over: what moves from now on is not of it.
  void freeze() {
    _frozen = true;
    for (final c in _controls) {
      c._after = _now(c);
    }
  }

  /// What the pass moved: the command that takes the controls from before it to
  /// after it (null: nothing changed), and the moves for automation. With
  /// [place] a control with such moves goes back to where it was.
  ({ControlsCommand? step, List<RecordedMoves> moves}) close({required bool place}) {
    final parts = <_Value>[], moves = <RecordedMoves>[];
    for (final c in _controls) {
      final now = c._after, line = _line(c);
      if (now == null || c._gone) continue;
      final automated = place && line.isNotEmpty;
      if (automated) moves.add((target: c.id as AutoTarget, name: c.name, lead: c._lead ?? line.first.$2, line: line));
      if (now != c._before) {
        parts.add((id: c.id, write: c._write, from: c._before, to: automated ? c._before : now));
      }
    }
    return (step: parts.isEmpty ? null : ControlsCommand(_values, parts), moves: moves);
  }

  /// [place] sets the controls [ids] for an earlier pass: this one began there,
  /// and they stay where they are now.
  void rebase(void Function() place, Set<Object> ids) {
    final was = [for (final c in _controls) if (ids.contains(c.id)) (c, _now(c))];
    place();
    for (final (c, value) in was) {
      final now = _now(c);
      if (value == null || now == null) continue;
      c._before = now;
      if (now != value) _set(c, value);
    }
  }

  /// [place] sets the controls of this pass, but not one that the user moves
  /// right now.
  void keepHeld(void Function() place) {
    final held = [
      for (final c in _controls)
        if (_now(c) case final v? when !c._gone && v != c._after) (c, v),
    ];
    place();
    for (final (c, v) in held) {
      _set(c, v);
    }
  }
}

typedef _Value = ({Object id, bool Function(Object) write, Object? from, Object? to});

/// Sets controls to where a gesture or a recording left them. A step on its
/// own when a recording was not placed.
class ControlsCommand implements EditCommand {
  ControlsCommand(this._values, this._parts);
  final ControllerLinks _values;
  final List<_Value> _parts;

  /// Whether it leaves some control elsewhere than before.
  bool get changes => _parts.any((p) => p.from != p.to);

  Set<Object> get ids => {for (final p in _parts) p.id};

  void _write(_Value p, Object? v) {
    if (v == null) return;
    p.id is AutoTarget ? _values.writeRaw(p.id as AutoTarget, v as double) : p.write(v);
  }

  @override
  bool apply(ProjectState s) {
    for (final p in _parts) {
      _write(p, p.to);
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    for (final p in _parts.reversed) {
      _write(p, p.from);
    }
  }

  @override
  String get label => 'Mover controles';
}
