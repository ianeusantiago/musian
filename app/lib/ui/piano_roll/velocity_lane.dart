import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import 'note_grid.dart' show noteColor;

const double kVelocityLaneHeight = 56;

/// Portuguese label + value for [prop] (hints, panel).
String formatNoteProp(NoteProp prop, double v) => switch (prop) {
      NoteProp.velocity => 'Velocidade: ${(v * 100).round()}%',
      NoteProp.pan => 'Pan: ${v.abs() < 0.005 ? 'C' : '${(v.abs() * 100).round()}% ${v < 0 ? 'E' : 'D'}'}',
      NoteProp.fine => 'Afinação fina: ${v >= 0 ? '+' : ''}${(v * 100).round()} cents',
      NoteProp.release => 'Release: ×${math.pow(2, (v - 0.5) * 4).toStringAsFixed(2)}',
      NoteProp.modX => 'Mod X: ${(v * 100).round()}%',
      NoteProp.modY => 'Mod Y: ${(v * 100).round()}%',
    };

/// Short lane-selector labels.
const kNotePropShort = {
  NoteProp.velocity: 'Vel',
  NoteProp.pan: 'Pan',
  NoteProp.fine: 'Fine',
  NoteProp.release: 'Rel',
  NoteProp.modX: 'ModX',
  NoteProp.modY: 'ModY',
};

/// The bottom property lane (FL event lane): bars at each note start for the
/// selected [NoteProp]. Drag sets the nearest note; Shift+drag draws a line
/// over a range of notes; Alt+click resets to the default; Alt+wheel adjusts
/// the selected notes (or the nearest one). One undo step per gesture.
class VelocityLane extends ConsumerStatefulWidget {
  const VelocityLane({super.key, required this.channelId, required this.notes});
  final int channelId;
  final List<NoteModel> notes;

  @override
  ConsumerState<VelocityLane> createState() => _VelocityLaneState();
}

class _VelocityLaneState extends ConsumerState<VelocityLane> {
  List<NoteModel>? _before;
  List<NoteModel> _live = const [];
  int? _id;
  Offset? _lineFrom;

  NoteProp get _prop => ref.read(pianoRollViewProvider).lane;

  double _value(double y, double h) {
    final prop = _prop;
    final t = (1 - y / h).clamp(0.0, 1.0);
    return prop.min + t * (prop.max - prop.min);
  }

  NoteModel? _nearest(double x) {
    final v = ref.read(pianoRollViewProvider);
    NoteModel? best;
    var bestD = 8.0;
    for (final n in widget.notes) {
      final d = (v.tickToX(n.start) - x).abs();
      final pref = v.selection.contains(n.id) ? -1 : 0;
      if (d + pref < bestD) {
        bestD = d + pref;
        best = n;
      }
    }
    return best;
  }

  void _apply(List<NoteModel> next) {
    _live = next;
    ref.read(channelRackProvider.notifier).applyNotes(widget.channelId, next);
  }

  void _down(PointerDownEvent e, double h) {
    final kb = HardwareKeyboard.instance;
    final prop = _prop;
    _before = widget.notes;
    _live = widget.notes;
    if (kb.isShiftPressed) {
      _lineFrom = e.localPosition;
      _line(e.localPosition, h);
      return;
    }
    final best = _nearest(e.localPosition.dx);
    if (best == null) {
      _before = null;
      return;
    }
    if (kb.isAltPressed) {
      _apply([for (final n in _live) n.id == best.id ? prop.set(n, prop.defaultValue) : n]);
      _hint(prop, prop.defaultValue);
      _up();
      return;
    }
    _id = best.id;
    _setOne(_value(e.localPosition.dy, h));
  }

  void _hint(NoteProp prop, double v) => ref.read(hintProvider.notifier).show(formatNoteProp(prop, v));

  void _setOne(double val) {
    final prop = _prop;
    _apply([for (final n in _live) n.id == _id ? prop.set(n, val) : n]);
    _hint(prop, val);
  }

  /// Shift+drag: notes whose start lies between the two points take the value
  /// of the straight line through them.
  void _line(Offset to, double h) {
    final from = _lineFrom!, b = _before!;
    final v = ref.read(pianoRollViewProvider);
    final prop = _prop;
    final x0 = math.min(from.dx, to.dx), x1 = math.max(from.dx, to.dx);
    final va = _value(from.dy, h), vb = _value(to.dy, h);
    _apply([
      for (final n in b)
        if (v.tickToX(n.start) case final x when x >= x0 - 1 && x <= x1 + 1)
          prop.set(n, (to.dx - from.dx).abs() < 1 ? vb : va + (vb - va) * ((x - from.dx) / (to.dx - from.dx)).clamp(0.0, 1.0))
        else
          n,
    ]);
    _hint(prop, vb);
  }

  void _move(PointerMoveEvent e, double h) {
    if (_lineFrom != null) {
      _line(e.localPosition, h);
    } else if (_id != null) {
      _setOne(_value(e.localPosition.dy, h));
    }
  }

  void _up() {
    final b = _before;
    if (b != null && !identical(b, _live)) {
      ref.read(channelRackProvider.notifier).commitNotes(widget.channelId, b, _live);
    }
    _before = null;
    _id = null;
    _lineFrom = null;
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !HardwareKeyboard.instance.isAltPressed || e.scrollDelta.dy == 0) return;
    final prop = _prop;
    final sel = ref.read(pianoRollViewProvider).selection;
    final near = _nearest(e.localPosition.dx);
    final ids = sel.isNotEmpty ? sel : {if (near != null) near.id};
    if (ids.isEmpty) return;
    final step = (e.scrollDelta.dy < 0 ? 1 : -1) * 0.02 * (prop.max - prop.min);
    final before = widget.notes;
    final after = [for (final n in before) ids.contains(n.id) ? prop.set(n, prop.get(n) + step) : n];
    ref.read(channelRackProvider.notifier).commitNotes(widget.channelId, before, after);
    final first = after.where((n) => ids.contains(n.id)).firstOrNull;
    if (first != null) _hint(prop, prop.get(first));
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    const h = kVelocityLaneHeight;
    return MouseRegion(
      onEnter: (_) => ref.read(hintProvider.notifier).show(
          '${v.lane.label}: arraste para ajustar  |  Shift: linha  |  Alt+clique: padrão  |  Alt+roda: ajustar'),
      child: Listener(
        key: const Key('prVelocity'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _down(e, h),
        onPointerMove: (e) => _move(e, h),
        onPointerUp: (_) => _up(),
        onPointerCancel: (_) => _up(),
        onPointerSignal: _signal,
        child: ClipRect(
          child: CustomPaint(
            size: const Size(double.infinity, h),
            painter: _LanePainter(v, p, widget.notes),
          ),
        ),
      ),
    );
  }
}

/// Lane selector (left of the lane): Velocity, Pan, Fine pitch, Release, Mod X, Mod Y.
class LaneSelector extends ConsumerWidget {
  const LaneSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final lane = ref.watch(pianoRollViewProvider.select((v) => v.lane));
    final n = ref.read(pianoRollViewProvider.notifier);
    return MenuAnchor(
      menuChildren: [
        for (final prop in NoteProp.values)
          MenuItemButton(
            key: Key('prLane-${prop.name}'),
            leadingIcon: MenuMark.radio(lane == prop),
            onPressed: () => n.setLane(prop),
            child: Text(prop.label),
          ),
      ],
      builder: (context, ctl, _) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref.read(hintProvider.notifier).show('Propriedade da faixa: ${lane.label}'),
        child: GestureDetector(
          key: const Key('prLaneMenu'),
          behavior: HitTestBehavior.opaque,
          onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
          child: Container(
            alignment: Alignment.center,
            color: ctl.isOpen ? p.gridLine : p.panel,
            child: Text('${kNotePropShort[lane]} ▾', style: TextStyle(fontSize: 10, color: p.textMuted)),
          ),
        ),
      ),
    );
  }
}

class _LanePainter extends CustomPainter {
  _LanePainter(this.v, this.p, this.notes);
  final PianoRollView v;
  final MusianPalette p;
  final List<NoteModel> notes;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = p.contentAlt);
    canvas.drawLine(Offset.zero, Offset(size.width, 0), Paint()..color = p.gridLine);
    final prop = v.lane;
    double y(double val) => size.height * (1 - (val - prop.min) / (prop.max - prop.min));
    final base = prop.bipolar ? y(0) : size.height;
    if (prop.bipolar) {
      canvas.drawLine(Offset(0, base), Offset(size.width, base), Paint()..color = p.gridLine);
    }
    for (final n in notes) {
      final x = v.tickToX(n.start);
      if (x < -4 || x > size.width + 4) continue;
      final top = y(prop.get(n));
      final paint = Paint()
        ..color = noteColor(p, n)
        ..strokeWidth = v.selection.contains(n.id) ? 3 : 2;
      canvas.drawLine(Offset(x + 1, base), Offset(x + 1, top), paint);
      canvas.drawCircle(Offset(x + 1, top), 3, paint);
    }
  }

  @override
  bool shouldRepaint(_LanePainter old) => old.v != v || old.p != p || old.notes != notes;
}
