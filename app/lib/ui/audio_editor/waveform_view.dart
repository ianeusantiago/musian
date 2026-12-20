import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/audio_editor.dart';
import '../../theme/musian_theme.dart';

/// Editor waveform: drag selects, Shift+drag extends, double-click selects
/// all, wheel scrolls, Ctrl+wheel zooms around the mouse. Peaks above 0 dBFS
/// are drawn red.
class WaveformView extends ConsumerStatefulWidget {
  const WaveformView({super.key, this.onFocus});

  /// Called on mouse down (the editor takes keyboard focus).
  final VoidCallback? onFocus;

  @override
  ConsumerState<WaveformView> createState() => _WaveformViewState();
}

class _WaveformViewState extends ConsumerState<WaveformView> {
  AudioEditor get _ed => ref.read(audioEditorProvider.notifier);

  // Peaks cache: (revision, viewStart, viewFrames, bins).
  (int, int, int, int)? _key;
  Float32List _peaks = Float32List(0);

  Float32List _peaksFor(AudioEditorModel m, int bins) {
    final k = (m.revision, m.viewStart, m.viewFrames, bins);
    if (k != _key) {
      _key = k;
      _peaks = _ed.peaks(bins);
    }
    return _peaks;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = ref.watch(audioEditorProvider);
    if (m == null) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final bins = math.max(1, w.floor());
      final peaks = _peaksFor(m, bins);
      int at(Offset o) => _ed.frameAt(o.dx, w);
      return Listener(
        onPointerDown: (_) => widget.onFocus?.call(),
        onPointerSignal: (e) {
          if (e is! PointerScrollEvent) return;
          if (HardwareKeyboard.instance.isControlPressed) {
            _ed.zoomAt(e.scrollDelta.dy < 0 ? 1.25 : 0.8, w <= 0 ? 0 : e.localPosition.dx / w);
          } else {
            final d = e.scrollDelta.dy != 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
            _ed.scrollBy((d / 100 * m.viewFrames * 0.1).round());
          }
        },
        child: GestureDetector(
          key: const Key('ae-wave'),
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onDoubleTap: _ed.selectAll,
          onTapDown: (d) =>
              _ed.beginSelect(at(d.localPosition), extend: HardwareKeyboard.instance.isShiftPressed),
          onHorizontalDragStart: (d) =>
              _ed.beginSelect(at(d.localPosition), extend: HardwareKeyboard.instance.isShiftPressed),
          onHorizontalDragUpdate: (d) => _ed.dragSelect(at(d.localPosition)),
          onHorizontalDragEnd: (_) => _ed.endSelect(),
          child: CustomPaint(
            size: Size.infinite,
            painter: _EditWavePainter(
              peaks: peaks,
              channels: m.channels,
              model: m,
              wave: p.accent,
              body: p.clipLilac,
              clip: p.record,
              select: p.accent.withValues(alpha: .18),
              cursor: p.text,
              grid: p.gridLine,
            ),
          ),
        ),
      );
    });
  }
}

class _EditWavePainter extends CustomPainter {
  _EditWavePainter({
    required this.peaks,
    required this.channels,
    required this.model,
    required this.wave,
    required this.body,
    required this.clip,
    required this.select,
    required this.cursor,
    required this.grid,
  });

  final Float32List peaks;
  final int channels;
  final AudioEditorModel model;
  final Color wave, body, clip, select, cursor, grid;

  double _x(int frame, Size s) =>
      model.viewFrames <= 0 ? 0 : (frame - model.viewStart) / model.viewFrames * s.width;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final sel = model.selection;
    if (sel != null) {
      final a = _x(sel.start, size).clamp(0.0, size.width);
      final b = _x(sel.end, size).clamp(0.0, size.width);
      canvas.drawRect(Rect.fromLTRB(a, 0, math.max(a + 1, b), size.height), Paint()..color = select);
    }
    final ch = math.max(1, channels);
    final bins = peaks.length ~/ (ch * 2);
    final laneH = size.height / ch;
    final ok = Paint()
      ..color = wave
      ..strokeWidth = 1;
    final hot = Paint()
      ..color = clip
      ..strokeWidth = 1;
    final line = Paint()..color = grid;
    for (var c = 0; c < ch; c++) {
      final mid = laneH * c + laneH / 2;
      final half = laneH / 2 - 2;
      canvas.drawLine(Offset(0, mid), Offset(size.width, mid), line);
      if (c > 0) canvas.drawLine(Offset(0, laneH * c), Offset(size.width, laneH * c), line);
      for (var b = 0; b < bins; b++) {
        final lo = peaks[(b * ch + c) * 2], hi = peaks[(b * ch + c) * 2 + 1];
        final x = (b + .5) * size.width / bins;
        final over = hi > 1 || lo < -1;
        canvas.drawLine(Offset(x, mid - hi.clamp(-1.0, 1.0) * half),
            Offset(x, mid - lo.clamp(-1.0, 1.0) * half), over ? hot : ok);
      }
    }
    final cx = _x(model.cursor, size);
    if (cx >= 0 && cx <= size.width) {
      canvas.drawLine(Offset(cx, 0), Offset(cx, size.height), Paint()..color = cursor.withValues(alpha: .6));
    }
    if (model.previewing && model.previewPos >= 0) {
      final px = _x(model.previewPos, size);
      canvas.drawLine(Offset(px, 0), Offset(px, size.height), Paint()
        ..color = body
        ..strokeWidth = 1.5);
    }
  }

  @override
  bool shouldRepaint(_EditWavePainter old) =>
      !identical(old.peaks, peaks) || !identical(old.model, model) || old.wave != wave;
}
