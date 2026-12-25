import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import 'look.dart';

/// Longest view the trigger holds still; longer ones run through.
const kTriggerMaxMs = 200.0;

/// First frame of the newest [frames] to show. With [trigger], where the signal
/// rises through zero; of the rises in reach the newest one before a full swing,
/// so a wave with several rises per cycle stands still too.
int scopeStart(StereoHistory h, int frames, {required bool trigger}) {
  final last = h.end - frames;
  if (!trigger || last <= 1) return math.max(0, last);
  final int first = math.max(1, last - math.max(2048, math.min(frames, 4096)));
  final d = h.data, mask = h.mask;
  var best = -1, bestSwing = 0.0, rise = -1, swing = 0.0;
  var before = d[((first - 1) & mask) * 2];
  // The swing after the last rise in reach still counts: a little beyond.
  final int stop = math.min(h.end, last + 2048);
  for (var f = first; f < stop; f++) {
    final v = d[(f & mask) * 2];
    if (before < 0 && v >= 0) {
      if (f > last) break;
      rise = f;
      swing = 0;
    } else if (rise >= 0) {
      if (v > swing) swing = v;
      if (v < 0) {
        if (swing >= bestSwing * .97) {
          best = rise;
          bestSwing = math.max(swing, bestSwing);
        }
        rise = -1;
      }
    }
    before = v;
  }
  if (rise >= 0 && swing >= bestSwing * .97) best = rise;
  return best < 0 ? last : best;
}

/// Onda: the last moments of both sides over time.
class ScopeModel extends VisualModel {
  ScopeModel(super.point, {this.timeMs = 20, this.trigger = true, this.gain = 1});
  double timeMs, gain;
  bool trigger;
  VisualFrame? frame;

  int get frames => ((frame?.sampleRate ?? 48000) * timeMs / 1000).round();

  @override
  bool onFrame(VisualFrame f, double dt) {
    frame = f;
    notifyListeners();
    // Until the last sound has left the view.
    return f.alive > 0 && f.quietFrames < frames + 4096 && f.loudEnd > 0;
  }

  @override
  void clear() => notifyListeners();
}

class ScopePainter extends CustomPainter {
  ScopePainter(this.model, this.look, {this.compact = false}) : super(repaint: model);
  final ScopeModel model;
  final VisualLook look;

  /// The small one of the toolbar: one line, no grid.
  final bool compact;

  late final _left = LightPen(look.line, look.glow, width: compact ? 1.2 : 1.7);
  late final _right = LightPen(look.soft, look.glow.withValues(alpha: look.glow.a * .6), width: 1.4);
  late final _axis = Paint()..color = look.gridStrong;
  late final _grid = Paint()..color = look.grid;
  Float32List _xy = Float32List(0);

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    if (!compact) {
      for (var k = 1; k < 10; k++) {
        canvas.drawRect(Rect.fromLTWH((size.width * k / 10).roundToDouble(), 0, 1, size.height), _grid);
      }
      for (final y in [.125, .25, .375, .625, .75, .875]) {
        canvas.drawRect(Rect.fromLTWH(0, (size.height * y).roundToDouble(), size.width, 1), _grid);
      }
    }
    canvas.drawRect(Rect.fromLTWH(0, mid.floorToDouble(), size.width, 1), _axis);
    final f = model.frame;
    if (f == null || f.alive <= 0 || f.loudEnd == 0) return;
    final n = math.max(2, model.frames);
    final start = scopeStart(f.history, n, trigger: model.trigger && model.timeMs <= kTriggerMaxMs);
    final amp = mid * (compact ? .9 : .92) * model.gain * f.alive;
    if (!compact) _side(canvas, size, f.history, start, n, 1, mid, amp, _right);
    _side(canvas, size, f.history, start, n, 0, mid, amp, _left);
  }

  void _side(Canvas canvas, Size size, StereoHistory h, int start, int n, int side, double mid, double amp, LightPen pen) {
    final d = h.data, mask = h.mask, end = h.end;
    final columns = size.width.ceil();
    final top = size.height - 1;
    double yOf(double v) {
      final y = mid - v * amp;
      return y < 1 ? 1 : (y > top ? top : y);
    }

    if (n <= columns * 3) {
      if (_xy.length != n * 2) _xy = Float32List(n * 2);
      final step = size.width / (n - 1);
      for (var i = 0; i < n; i++) {
        final f = start + i;
        _xy[i * 2] = i * step;
        _xy[i * 2 + 1] = yOf(f < 0 || f >= end ? 0 : d[(f & mask) * 2 + side]);
      }
    } else {
      // More frames than pixels: the lowest and highest of each column.
      if (_xy.length != columns * 4) _xy = Float32List(columns * 4);
      for (var c = 0; c < columns; c++) {
        final a = start + n * c ~/ columns, b = math.min(end, start + n * (c + 1) ~/ columns);
        var lo = 0.0, hi = 0.0;
        for (var f = a < 0 ? 0 : a; f < b; f++) {
          final v = d[(f & mask) * 2 + side];
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
        final x = c + .5, up = c.isEven;
        _xy[c * 4] = x;
        _xy[c * 4 + 1] = yOf(up ? lo : hi);
        _xy[c * 4 + 2] = x;
        _xy[c * 4 + 3] = yOf(up ? hi : lo);
      }
    }
    pen.points(canvas, _xy);
  }

  @override
  bool shouldRepaint(ScopePainter old) => old.model != model || old.look != look || old.compact != compact;
}
