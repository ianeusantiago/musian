import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import '../../engine/engine_api.dart';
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
  final _names = List.generate(8, (_) => LiveText(size: 10));
  final _values = List.generate(8, (_) => LiveText(size: 28));
  final _small = List.generate(4, (_) => LiveText(size: 11));

  @override
  void paint(Canvas canvas, Size size) {
    final bars = Rect.fromLTWH(40, 16, math.min(150, size.width * .3), size.height - 44);
    double y(double db) => bars.top + bars.height * ((_top - db) / (_top - LevelsModel.floor)).clamp(0.0, 1.0);
    var i = 0;
    for (final db in const [0, -6, -12, -18, -24, -36, -48, -60]) {
      canvas.drawRect(Rect.fromLTRB(bars.left, y(db.toDouble()).roundToDouble(), bars.right, y(db.toDouble()).roundToDouble() + 1),
          Paint()..color = db == 0 ? look.gridStrong : look.grid);
      _scale[i++].paint(canvas, '$db', look.label, Offset(bars.left - 7, y(db.toDouble())), Alignment.centerRight);
    }
    final w = (bars.width - 14) / 2;
    for (var c = 0; c < 2; c++) {
      _tube(canvas, Rect.fromLTWH(bars.left + c * (w + 14), bars.top, w, bars.height), y, c);
      _small[c].paint(canvas, c == 0 ? 'E' : 'D', look.label, Offset(bars.left + c * (w + 14) + w / 2, bars.bottom + 13),
          Alignment.center);
    }

    final l = model.loudness, left = bars.right + 34, cell = (size.width - left - 12) / 2;
    final rows = (size.height - 32) / 3;
    final peak = math.max(model.held(0), model.held(1)), rms = math.max(model.rms(0), model.rms(1));
    for (final (k, name, v, unit, hot) in [
      (0, 'Integrado', l.integrated, 'LUFS', false),
      (1, 'Pico verdadeiro', l.truePeak, 'dBTP', l.truePeak > -.05),
      (2, 'Curto prazo', l.shortTerm, 'LUFS', false),
      (3, 'Momentâneo', l.momentary, 'LUFS', false),
      (4, 'Pico', peak, 'dBFS', peak > 0),
      (5, 'RMS', rms, 'dBFS', false),
    ]) {
      final at = Offset(left + k % 2 * cell, 18 + k ~/ 2 * rows);
      _names[k].paint(canvas, name, look.label, at);
      _values[k].paint(canvas, levelText(v), hot ? look.hot : look.line, at + const Offset(0, 13));
      final wide = _values[k].layout(levelText(v), hot ? look.hot : look.line).width;
      _units[k].paint(canvas, unit, look.label, at + Offset(wide + 6, 33));
    }
  }

  final _units = List.generate(6, (_) => LiveText(size: 9));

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
