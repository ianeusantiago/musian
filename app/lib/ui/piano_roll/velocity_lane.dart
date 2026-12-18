import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/notes.dart';
import '../../state/piano_roll_view.dart';
import '../../theme/musian_theme.dart';
import 'note_grid.dart' show noteFill;

const double kVelocityLaneHeight = 56;

/// Velocity bars at each note start; dragging a bar sets its velocity
/// (one undo step per drag).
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

  double _vel(double y, double h) => (1 - y / h).clamp(0.0, 1.0);

  void _down(PointerDownEvent e, double h) {
    final v = ref.read(pianoRollViewProvider);
    NoteModel? best;
    var bestD = 8.0;
    for (final n in widget.notes) {
      final d = (v.tickToX(n.start) - e.localPosition.dx).abs();
      final pref = v.selection.contains(n.id) ? -1 : 0;
      if (d + pref < bestD) {
        bestD = d + pref;
        best = n;
      }
    }
    if (best == null) return;
    _before = widget.notes;
    _live = widget.notes;
    _id = best.id;
    _setVel(_vel(e.localPosition.dy, h));
  }

  void _setVel(double vel) {
    _live = [for (final n in _live) n.id == _id ? n.copyWith(velocity: vel) : n];
    ref.read(channelRackProvider.notifier).applyNotes(widget.channelId, _live);
    ref.read(hintProvider.notifier).show('Velocidade: ${(vel * 100).round()}%');
  }

  void _up() {
    final b = _before;
    if (b != null) ref.read(channelRackProvider.notifier).commitNotes(widget.channelId, b, _live);
    _before = null;
    _id = null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(pianoRollViewProvider);
    const h = kVelocityLaneHeight;
    return Listener(
      key: const Key('prVelocity'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => _down(e, h),
      onPointerMove: (e) {
        if (_id != null) _setVel(_vel(e.localPosition.dy, h));
      },
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: ClipRect(
        child: CustomPaint(
          size: const Size(double.infinity, h),
          painter: _LanePainter(v, p, widget.notes),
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
    for (final n in notes) {
      final x = v.tickToX(n.start);
      if (x < -4 || x > size.width + 4) continue;
      final top = size.height * (1 - n.velocity);
      final paint = Paint()
        ..color = noteFill(p.accent, n)
        ..strokeWidth = v.selection.contains(n.id) ? 3 : 2;
      canvas.drawLine(Offset(x + 1, size.height), Offset(x + 1, top), paint);
      canvas.drawCircle(Offset(x + 1, top), 3, paint);
    }
  }

  @override
  bool shouldRepaint(_LanePainter old) => old.v != v || old.p != p || old.notes != notes;
}
