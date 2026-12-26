import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import '../../engine/engine_api.dart';
import 'clock_window.dart' show timeText;
import 'look.dart';

/// "-14.2", "-∞" for silence.
String levelText(double db) {
  if (db <= kFloorDb) return '-∞';
  final t = db.toStringAsFixed(1);
  return t == '-0.0' ? '0.0' : t;
}

/// Níveis: peak and RMS per side, loudness and true peak.
class LevelsModel extends VisualModel {
  LevelsModel(super.point);
  static const _fall = 20.0, _holdFor = 1.5;
  final _peak = [kFloorDb, kFloorDb], _held = [kFloorDb, kFloorDb], _rms = [kFloorDb, kFloorDb], _age = [0.0, 0.0];
  Loudness loudness = kNoLoudness;

  /// Where integrated and true peak started to count.
  int since = 0, sampleRate = 48000;

  /// Bottom of the bars.
  static const floor = -60.0;

  double peak(int side) => _peak[side];
  double held(int side) => _held[side];
  double rms(int side) => _rms[side];

  @override
  bool get wantsLoudness => true;

  @override
  bool onFrame(VisualFrame f, double dt) {
    loudness = f.loudness;
    since = f.since;
    sampleRate = f.sampleRate;
    final h = f.history;
    var moving = loudness.live && loudness.shortTerm > kFloorDb;
    for (var c = 0; c < 2; c++) {
      var top = 0.0;
      for (int k = h.end - math.min(f.fresh, h.capacity); k < h.end; k++) {
        final v = h.data[(k & h.mask) * 2 + c].abs();
        if (v > top) top = v;
      }
      var p = math.max(dbOf(top), _peak[c] - _fall * dt);
      if (p < floor) p = kFloorDb;
      _peak[c] = p;
      if (p >= _held[c]) {
        _held[c] = p;
        _age[c] = 0;
      } else if ((_age[c] += dt) > _holdFor) {
        _held[c] = p;
      }
      final r = c == 0 ? loudness.rmsL : loudness.rmsR;
      _rms[c] = r;
      if (p > kFloorDb || _held[c] > kFloorDb || r > floor) moving = true;
    }
    notifyListeners();
    return moving;
  }

  @override
  void clear() {
    for (var c = 0; c < 2; c++) {
      _peak[c] = _held[c] = _rms[c] = kFloorDb;
    }
    loudness = kNoLoudness;
    notifyListeners();
  }
}

class LevelsPainter extends CustomPainter {
  LevelsPainter(this.model, this.look) : super(repaint: model);
  final LevelsModel model;
  final VisualLook look;
  static const _top = 6.0;

  final _scale = List.generate(8, (_) => LiveText(size: 9));
  final _sides = List.generate(2, (_) => LiveText(size: 11));
  final _names = List.generate(6, (_) => LiveText());
  final _values = List.generate(6, (_) => LiveText());
  final _units = List.generate(6, (_) => LiveText());
  final _since = LiveText();

  /// Columns and rows of numbers, the most first; Integrado is always there.
  static const _grids = [(2, 3), (1, 6), (4, 1), (2, 2), (1, 4), (3, 1), (1, 3), (2, 1), (1, 2), (1, 1)];

  @override
  void paint(Canvas canvas, Size size) {
    // Too small for a scale beside the bars and names below them.
    final roomy = size.width >= 280 && size.height >= 90;
    final edge = roomy ? 16.0 : 4.0;
    final bars = Rect.fromLTWH(roomy ? 40 : 12, roomy ? edge : 7, math.min(150, size.width * (roomy ? .3 : .22)),
        size.height - (roomy ? 44 : 14));
    double y(double db) => bars.top + bars.height * ((_top - db) / (_top - LevelsModel.floor)).clamp(0.0, 1.0);
    var i = 0;
    var last = double.negativeInfinity;
    for (final db in const [0, -6, -12, -18, -24, -36, -48, -60]) {
      final at = y(db.toDouble());
      canvas.drawRect(Rect.fromLTRB(bars.left, at.roundToDouble(), bars.right, at.roundToDouble() + 1),
          Paint()..color = db == 0 ? look.gridStrong : look.grid);
      if (!roomy || at - last < 12) continue;
      last = at;
      _scale[i++].paint(canvas, '$db', look.label, Offset(bars.left - 7, at), Alignment.centerRight);
    }
    final gap = roomy ? 14.0 : 6.0, w = (bars.width - gap) / 2;
    for (var c = 0; c < 2; c++) {
      final tube = Rect.fromLTWH(bars.left + c * (w + gap), bars.top, w, bars.height);
      _tube(canvas, tube, y, c);
      if (roomy) {
        _sides[c].paint(
            canvas, c == 0 ? 'E' : 'D', look.label, Offset(tube.center.dx, bars.bottom + 13), Alignment.center);
      }
    }
    _numbers(canvas, Rect.fromLTRB(bars.right + (roomy ? 34 : 16), edge, size.width - 8, size.height - edge),
        (size.width / 620).clamp(1.0, 2.0));
  }

  void _numbers(Canvas canvas, Rect r, double largest) {
    // Where the measure did not begin with the song, it says so.
    final frames = model.since, rate = model.sampleRate;
    final since = frames > rate ~/ 5 ? 'desde ${timeText(frames, rate)}' : null;
    late int cols, rows;
    late double cellW, cellH, scale;
    late bool beside;
    for (final (c, n) in _grids) {
      cols = c;
      rows = n;
      cellW = r.width / c;
      // The mark goes next to the name, or below all if that is too narrow.
      beside = since == null || (9 + 2 + since.length) * 6.0 * largest <= cellW - 8;
      cellH = (r.height - (beside ? 0 : 11)) / n;
      scale = [largest, (cellH - 4) / 41.8, (cellH - 14) / 30.8, (cellW - 36) / 101].reduce(math.min);
      if (scale >= .68) break;
    }
    scale = math.max(scale, .5);
    final small = math.max(9.0, 10 * scale), unitSize = math.max(8.0, 9 * scale);
    final l = model.loudness;
    final peak = math.max(model.held(0), model.held(1)), rms = math.max(model.rms(0), model.rms(1));
    for (final (k, name, v, unit, hot) in [
      (0, 'Integrado', l.integrated, 'LUFS', false),
      (1, 'Pico verdadeiro', l.truePeak, 'dBTP', l.truePeak > -.05),
      (2, 'Curto prazo', l.shortTerm, 'LUFS', false),
      (3, 'Momentâneo', l.momentary, 'LUFS', false),
      (4, 'Pico', peak, 'dBFS', peak > 0),
      (5, 'RMS', rms, 'dBFS', false),
    ].take(cols * rows)) {
      final at = r.topLeft + Offset(k % cols * cellW, k ~/ cols * cellH), color = hot ? look.hot : look.line;
      _names[k]
        ..size = small
        ..paint(canvas, name, look.label, at);
      final below = at + Offset(0, small * 1.1 + 2), text = levelText(v);
      _values[k]
        ..size = 28 * scale
        ..paint(canvas, text, color, below);
      _units[k]
        ..size = unitSize
        ..paint(canvas, unit, look.label,
            below + Offset(_values[k].layout(text, color).width + 6, 27 * scale), Alignment.bottomLeft);
      if (k == 0 && beside && since != null) {
        _since
          ..size = small
          ..paint(canvas, since, look.line, at + Offset(_names[0].layout(name, look.label).width + small * 1.2, 0));
      }
    }
    if (!beside) {
      _since
        ..size = 9
        ..paint(canvas, since!, look.line, r.bottomLeft, Alignment.bottomLeft);
    }
  }

  /// A glass tube: the peak as light, the RMS as the denser part of it.
  void _tube(Canvas canvas, Rect r, double Function(double) y, int c) {
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(7));
    canvas.drawRRect(rr, Paint()..color = look.dark ? const Color(0x33C9B6FF) : const Color(0x1F753BBD));
    canvas.save();
    canvas.clipRRect(rr);
    final p = model.peak(c), rms = model.rms(c);
    if (p > kFloorDb) {
      final top = y(p);
      canvas.drawRect(
          Rect.fromLTRB(r.left, top, r.right, r.bottom),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [look.soft, look.soft.withValues(alpha: .35)],
            ).createShader(r));
      if (p > 0) canvas.drawRect(Rect.fromLTRB(r.left, top, r.right, y(0)), Paint()..color = look.hot);
      canvas.drawRect(Rect.fromLTWH(r.left, top, r.width, 1.5), Paint()..color = look.line);
    }
    if (rms > LevelsModel.floor) {
      canvas.drawRect(Rect.fromLTRB(r.left, y(rms), r.right, r.bottom), Paint()..color = look.fillTop);
    }
    final held = model.held(c);
    if (held > kFloorDb) {
      canvas.drawRect(Rect.fromLTWH(r.left, y(held) - 1, r.width, 2), Paint()..color = held > 0 ? look.hot : look.line);
    }
    // Light along the glass.
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(r.left + 4, r.top + 5, r.width * .22, r.height - 10), const Radius.circular(6)),
        Paint()..color = Color(look.dark ? 0x1FFFFFFF : 0x59FFFFFF));
    canvas.restore();
    canvas.drawRRect(
        rr.deflate(.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = look.gridStrong);
  }

  @override
  bool shouldRepaint(LevelsPainter old) => old.model != model || old.look != look;
}
