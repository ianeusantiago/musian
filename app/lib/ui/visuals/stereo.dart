import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import 'look.dart';

/// Estéreo: left against right, turned so that mono stands upright, and how
/// alike the sides are (+1 the same, 0 unrelated, -1 opposite).
class StereoModel extends VisualModel {
  StereoModel(super.point);
  VisualFrame? frame;
  double _ll = 0, _rr = 0, _lr = 0, correlation = 0;

  /// Grows the picture to the diamond: down at once, up over seconds.
  double zoom = 1;
  static const maxZoom = 32.0;

  /// Seconds of sound since the view opened.
  double _shown = 0;

  /// Frames drawn: 50 ms.
  static const int trail = 2400;

  @override
  bool onFrame(VisualFrame f, double dt) {
    frame = f;
    final keep = math.exp(-dt / .3);
    _ll *= keep;
    _rr *= keep;
    _lr *= keep;
    final h = f.history;
    var top = 0.0;
    for (int k = h.end - math.min(f.fresh, h.capacity); k < h.end; k++) {
      final l = h.left(k), r = h.right(k);
      _ll += l * l;
      _rr += r * r;
      _lr += l * r;
      top = math.max(top, math.max(l.abs(), r.abs()));
    }
    if (top > 0) {
      final want = (.9 / top).clamp(.9, maxZoom);
      // In steps of loudness, not of size: the same speed at every level.
      zoom = want <= zoom ? zoom + (want - zoom) * (1 - math.exp(-dt / .04)) : math.min(want, zoom * math.exp(dt / (_shown < 1 ? .2 : 2.5)));
      _shown += dt;
    }
    final e = _ll * _rr;
    final target = _ll + _rr < 1e-6 || e <= 0 ? 0.0 : (_lr / math.sqrt(e)).clamp(-1.0, 1.0);
    correlation += (target - correlation) * (1 - math.exp(-dt / .08));
    if (target == 0 && correlation.abs() < .004) correlation = 0;
    notifyListeners();
    return correlation != 0 || (f.alive > 0 && f.loudEnd > 0 && f.quietFrames < trail);
  }

  @override
  void clear() {
    _ll = _rr = _lr = correlation = 0;
    zoom = 1;
    _shown = 0;
    notifyListeners();
  }
}

class StereoPainter extends CustomPainter {
  StereoPainter(this.model, this.look) : super(repaint: model);
  final StereoModel model;
  final VisualLook look;

  static const _chunk = StereoModel.trail ~/ 3;
  final _xy = Float32List((_chunk + 1) * 2);
  late final _grid = Paint()
    ..color = look.gridStrong
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  late final _trails = [
    for (final a in const [.14, .3, .75])
      Paint()
        ..color = look.line.withValues(alpha: a)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
  ];
  late final _halo = Paint()
    ..color = look.glow.withValues(alpha: look.glow.a * .7)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 5
    ..strokeJoin = StrokeJoin.round;
  final _labels = List.generate(7, (_) => LiveText(size: 10));
  final _zoom = LiveText(size: 10);
  final _value = LiveText(size: 13);

  @override
  void paint(Canvas canvas, Size size) {
    final low = size.height < 110; // no room for a bar and names
    final bar = low ? 0.0 : 30.0;
    final c = Offset(size.width / 2, (size.height - bar) / 2 + (low ? 0 : 2));
    final r = math.max(10.0, math.min(size.width / 2 - 8, (size.height - bar) / 2) - (low ? 4 : 10));
    final diamond = Path()
      ..moveTo(c.dx, c.dy - r)
      ..lineTo(c.dx + r, c.dy)
      ..lineTo(c.dx, c.dy + r)
      ..lineTo(c.dx - r, c.dy)
      ..close();
    canvas
      ..drawPath(diamond, Paint()..color = look.grid)
      ..drawPath(diamond, _grid)
      ..drawLine(c - Offset(0, r), c + Offset(0, r), _grid)
      ..drawLine(c - Offset(r, 0), c + Offset(r, 0), _grid)
      ..drawLine(c - Offset(r / 2, r / 2), c + Offset(r / 2, r / 2), Paint()..color = look.grid)
      ..drawLine(c - Offset(r / 2, -r / 2), c + Offset(r / 2, -r / 2), Paint()..color = look.grid);
    if (!low) {
      _labels[0].paint(canvas, 'E', look.label, c + Offset(-r / 2 - 8, -r / 2 - 8), Alignment.center);
      _labels[1].paint(canvas, 'D', look.label, c + Offset(r / 2 + 8, -r / 2 - 8), Alignment.center);
      _labels[2].paint(canvas, 'M', look.label, c + Offset(8, -r + 2), Alignment.centerLeft);
      _labels[3].paint(canvas, 'S', look.label, c + Offset(r + 6, 0), Alignment.centerLeft);
    }

    final f = model.frame;
    if (f != null && f.alive > 0 && f.loudEnd > 0) {
      final h = f.history, g = r / 2 * model.zoom * f.alive;
      canvas.save();
      canvas.clipPath(diamond);
      for (var k = 0; k < 3; k++) {
        final from = h.end - StereoModel.trail + k * _chunk;
        for (var i = 0; i <= _chunk; i++) {
          final at = math.min(from + i, h.end - 1);
          final l = at < 0 ? 0.0 : h.left(at), rt = at < 0 ? 0.0 : h.right(at);
          _xy[i * 2] = c.dx + (rt - l) * g;
          _xy[i * 2 + 1] = c.dy - (l + rt) * g;
        }
        if (k == 2) canvas.drawRawPoints(ui.PointMode.polygon, _xy, _halo);
        canvas.drawRawPoints(ui.PointMode.polygon, _xy, _trails[k]);
      }
      canvas.restore();
    }
    _zoom.paint(canvas, 'Zoom ×${model.zoom.toStringAsFixed(1)}', look.label, low ? const Offset(8, 5) : const Offset(12, 10));
    if (low) {
      _value.paint(canvas, _text, model.correlation < -.05 ? look.hot : look.line, Offset(size.width - 8, size.height - 5),
          Alignment.bottomRight);
    } else if (size.width >= 440) {
      _bar(canvas, Rect.fromLTWH(size.width / 2 - 100, size.height - 24, 200, 8), wide: true);
    } else {
      _bar(canvas, Rect.fromLTRB(36, size.height - 24, size.width - 88, size.height - 16), wide: false);
    }
  }

  String get _text => (model.correlation.abs() < .005 ? 0.0 : model.correlation).toStringAsFixed(2);

  void _bar(Canvas canvas, Rect r, {required bool wide}) {
    final v = model.correlation, x = r.center.dx + v * (r.width / 2 - 4);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(4));
    canvas.drawRRect(rr, Paint()..color = look.gridStrong);
    final bad = v < -.05;
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(
        Rect.fromLTRB(math.min(x, r.center.dx), r.top, math.max(x, r.center.dx), r.bottom),
        Paint()..color = bad ? look.hot : look.fillTop);
    canvas.restore();
    canvas
      ..drawCircle(Offset(x, r.center.dy), 7, Paint()..color = bad ? look.hot : look.line)
      ..drawCircle(Offset(x - 1.5, r.center.dy - 2), 2.4, Paint()..color = const Color(0xCCFFFFFF));
    _labels[4].paint(canvas, '-1', look.label, r.centerLeft - const Offset(12, 0), Alignment.centerRight);
    _labels[5].paint(canvas, '+1', look.label, r.centerRight + const Offset(12, 0), Alignment.centerLeft);
    if (wide) _labels[6].paint(canvas, 'Correlação', look.label, r.centerLeft - const Offset(36, 0), Alignment.centerRight);
    _value.paint(canvas, _text, look.line, r.centerRight + Offset(wide ? 36 : 34, 0), Alignment.centerLeft);
  }

  @override
  bool shouldRepaint(StereoPainter old) => old.model != model || old.look != look;
}
