import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/markers.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';

const double kRulerHeight = 22;

/// Bar/beat ruler. Click sets the playhead (snapped), Ctrl+drag sets the loop
/// region, right-click clears it. Local x = time axis px (origin at 0).
class Ruler extends ConsumerStatefulWidget {
  const Ruler({super.key, required this.width});
  final double width;

  @override
  ConsumerState<Ruler> createState() => _RulerState();
}

class _RulerState extends ConsumerState<Ruler> {
  bool _looping = false;
  int _loopAnchor = 0;

  int _frameAt(double x) {
    final v = ref.read(playlistViewProvider);
    final s = ref.read(projectProvider);
    return snapFrame(pxToFrame(x, v.pxPerBeat, s.bpm, s.sampleRate), snapBypassed ? Snap.none : v.snap, s.bpm, s.sampleRate,
            bars: ref.read(markersProvider.notifier).bars)
        .clamp(0, 1 << 40);
  }

  void _down(PointerDownEvent e) {
    final proj = ref.read(projectProvider.notifier);
    if (e.buttons == kSecondaryMouseButton) {
      proj.clearLoop();
      return;
    }
    if (e.buttons != kPrimaryMouseButton) return;
    if (HardwareKeyboard.instance.isControlPressed) {
      _looping = true;
      _loopAnchor = _frameAt(e.localPosition.dx);
    } else {
      _looping = false;
      proj.seek(_frameAt(e.localPosition.dx));
    }
  }

  void _move(PointerMoveEvent e) {
    if (e.buttons != kPrimaryMouseButton) return;
    final proj = ref.read(projectProvider.notifier);
    final f = _frameAt(e.localPosition.dx);
    if (_looping) {
      if (f != _loopAnchor) {
        proj.setLoop(f < _loopAnchor ? f : _loopAnchor, f < _loopAnchor ? _loopAnchor : f);
      }
    } else {
      proj.seek(f);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ppb = ref.watch(playlistViewProvider.select((v) => v.pxPerBeat));
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    final sr = ref.watch(projectProvider.select((s) => s.sampleRate));
    final loop = ref.watch(projectProvider.select((s) => s.loop));
    ref.watch(markersProvider);
    final bars = ref.read(markersProvider.notifier).bars;
    return MouseRegion(
      onEnter: (_) => ref.read(hintProvider.notifier).show(
          'Clique: mover  |  Ctrl+arrastar: selecionar (loop; Ctrl+Insert / Ctrl+Delete: inserir / remover tempo, também em pistas travadas)  |  clique direito: limpar'),
      onExit: (_) => ref.read(hintProvider.notifier).clear(),
      child: Listener(
      key: const Key('ruler'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerMove: _move,
      child: CustomPaint(
        size: Size(widget.width, kRulerHeight),
        painter: _RulerPainter(
          ppb: ppb,
          bars: bars,
          bg: dark ? const Color(0xFF202027) : p.panel,
          line: dark ? p.panel : const Color(0xFFDDDAE4),
          tick: p.textMuted,
          accent: p.accent,
          loopStartPx: loop == null ? null : frameToPx(loop.start, ppb, bpm, sr),
          loopEndPx: loop == null ? null : frameToPx(loop.end, ppb, bpm, sr),
        ),
      ),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter({
    required this.ppb,
    required this.bars,
    required this.bg,
    required this.line,
    required this.tick,
    required this.accent,
    required this.loopStartPx,
    required this.loopEndPx,
  });
  final double ppb;
  final BarMap bars;
  final Color bg, line, tick, accent;
  final double? loopStartPx, loopEndPx;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    canvas.drawRect(Rect.fromLTWH(0, size.height - 1, size.width, 1), Paint()..color = line);
    if (loopStartPx != null) {
      canvas.drawRect(
        Rect.fromLTRB(loopStartPx!, 0, loopEndPx!, size.height),
        Paint()..color = accent.withValues(alpha: .35),
      );
      final edge = Paint()..color = accent;
      canvas.drawRect(Rect.fromLTWH(loopStartPx!, 0, 2, size.height), edge);
      canvas.drawRect(Rect.fromLTWH(loopEndPx! - 2, 0, 2, size.height), edge);
    }
    final tp = Paint()..color = tick.withValues(alpha: .5);
    final barPaint = Paint()..color = tick;
    double px(int t) => t / kTicksPerBeat * ppb;
    // Label every bar, or every Nth when bars are too narrow.
    final barPx = ppb * 4;
    final labelEvery = barPx >= 40 ? 1 : (80 / barPx).ceil();
    for (var b = 0;; b++) {
      final start = bars.barStart(b);
      final x = px(start);
      if (x > size.width) break;
      final next = bars.barStart(b + 1);
      final beat = bars.beatTicksAt(start);
      canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), barPaint);
      if (ppb >= 14) {
        for (var t = start + beat; t < next; t += beat) {
          canvas.drawRect(Rect.fromLTWH(px(t), size.height - 6, 1, 5), tp);
        }
      }
      if (b % labelEvery == 0) {
        final t = TextPainter(
          text: TextSpan(
            text: '${b + 1}',
            style: musianMono.copyWith(fontSize: 10, color: tick),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        t.paint(canvas, Offset(x + 4, 4));
      }
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) =>
      o.ppb != ppb ||
      !identical(o.bars, bars) ||
      o.bg != bg ||
      o.line != line ||
      o.tick != tick ||
      o.accent != accent ||
      o.loopStartPx != loopStartPx ||
      o.loopEndPx != loopEndPx;
}
