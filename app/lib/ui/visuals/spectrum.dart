import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart' show kFloorDb;
import '../../state/effects.dart' show formatHz;
import '../../state/visuals.dart';
import 'look.dart';

/// dB at the top of the spectrum.
const kSpectrumTop = 6.0;

/// Espectro: level over frequency; up at once, down 36 dB per second.
class SpectrumModel extends VisualModel {
  SpectrumModel(super.point, {this.fft = 4096, this.slope = 0, this.hold = true, this.floorDb = -90});
  int fft;
  double slope, floorDb;
  bool hold;

  static const _fall = 36.0, _holdFor = 1.0, _heldFall = 18.0;
  final _level = Float32List(kSpectrumBins)..fillRange(0, kSpectrumBins, kFloorDb);
  final _held = Float32List(kSpectrumBins)..fillRange(0, kSpectrumBins, kFloorDb);
  final _age = Float32List(kSpectrumBins);

  /// Octaves over 1 kHz, per bin.
  static final _octave = Float32List.fromList(
      [for (var b = 0; b < kSpectrumBins; b++) math.log(hzOfBin(b.toDouble()) / 1000) / math.ln2]);

  @override
  int get fftSize => fft;

  double level(int bin) => _level[bin];
  double held(int bin) => _held[bin];

  /// The loudest point as measured (without the slope); null in silence.
  ({double hz, double db})? top;
  double _topAge = 1;

  @override
  bool onFrame(VisualFrame f, double dt) {
    final s = f.spectra[fft];
    var moving = false;
    final fall = _fall * dt, heldFall = _heldFall * dt;
    for (var b = 0; b < kSpectrumBins; b++) {
      final v = s == null || s[b] <= kFloorDb ? kFloorDb : s[b] + slope * _octave[b];
      var l = _level[b] - fall;
      if (v > l) l = v;
      _level[b] = l < kFloorDb ? kFloorDb : l;
      if (l >= _held[b]) {
        _held[b] = _level[b];
        _age[b] = 0;
      } else if ((_age[b] += dt) > _holdFor) {
        _held[b] = math.max(_level[b], _held[b] - heldFall);
      }
      if (_level[b] > floorDb || (hold && _held[b] > floorDb)) moving = true;
    }
    // Ten times a second: it has to be read.
    if ((_topAge += dt) >= .1) {
      _topAge = 0;
      top = null;
      if (s != null) {
        var k = 0;
        for (var b = 1; b < kSpectrumBins; b++) {
          if (s[b] > s[k]) k = b;
        }
        if (s[k] > floorDb) top = (hz: hzOfBin(k.toDouble()), db: s[k]);
      }
    }
    notifyListeners();
    return moving;
  }

  @override
  void clear() {
    _level.fillRange(0, kSpectrumBins, kFloorDb);
    _held.fillRange(0, kSpectrumBins, kFloorDb);
    top = null;
    _topAge = 1;
    notifyListeners();
  }
}

class SpectrumPainter extends CustomPainter {
  SpectrumPainter(this.model, this.look, {this.compact = false}) : super(repaint: model);
  final SpectrumModel model;
  final VisualLook look;
  final bool compact;

  late final _pen = LightPen(look.line, look.glow, width: compact ? 1.2 : 1.8);
  late final _heldPaint = Paint()
    ..color = look.soft.withValues(alpha: .85)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  late final _grid = Paint()..color = look.grid;
  late final _strong = Paint()..color = look.gridStrong;
  final _fill = Paint();
  Size? _fillFor;
  final _labels = <LiveText>[];
  final _readout = LiveText(size: 11);
  static const _hz = [30, 50, 100, 200, 300, 500, 1000, 2000, 3000, 5000, 10000];

  double _y(double db, Size s) {
    final floor = model.floorDb;
    return (s.height * (kSpectrumTop - db) / (kSpectrumTop - floor)).clamp(0, s.height + 4);
  }

  static double _x(double hz, Size s) => binOfHz(hz) / (kSpectrumBins - 1) * s.width;

  LiveText _label(int i) {
    while (_labels.length <= i) {
      _labels.add(LiveText(size: 9));
    }
    return _labels[i];
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!compact) _paintGrid(canvas, size);
    final line = Path(), held = Path();
    final dx = size.width / (kSpectrumBins - 1);
    var any = false;
    for (var b = 0; b < kSpectrumBins; b++) {
      final y = _y(model.level(b), size), x = b * dx;
      if (model.level(b) > model.floorDb) any = true;
      b == 0 ? line.moveTo(x, y) : line.lineTo(x, y);
    }
    if (any) {
      if (_fillFor != size) {
        _fillFor = size;
        _fill.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.fillTop, look.fillBottom],
        ).createShader(Offset.zero & size);
      }
      canvas.drawPath(
          Path.from(line)
            ..lineTo(size.width, size.height + 4)
            ..lineTo(0, size.height + 4)
            ..close(),
          _fill);
      _pen.path(canvas, line);
    }
    if (model.hold && !compact) {
      var up = false;
      for (var b = 0; b < kSpectrumBins; b++) {
        final v = model.held(b);
        if (v > model.floorDb) {
          up ? held.lineTo(b * dx, _y(v, size)) : held.moveTo(b * dx, _y(v, size));
          up = true;
        } else {
          up = false;
        }
      }
      canvas.drawPath(held, _heldPaint);
    }
    if (compact) return;
    if (model.top case final t?) {
      _readout.paint(canvas, '${formatHz(t.hz)}   ${t.db.toStringAsFixed(1)} dB', look.line,
          Offset(size.width - 12, 10), Alignment.topRight);
    }
  }

  void _paintGrid(Canvas canvas, Size size) {
    var i = 0;
    for (final hz in _hz) {
      final x = _x(hz.toDouble(), size).roundToDouble(), ten = hz == 100 || hz == 1000 || hz == 10000;
      canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), ten ? _strong : _grid);
      if (ten) {
        _label(i++).paint(canvas, hz >= 1000 ? '${hz ~/ 1000}k' : '$hz', look.label, Offset(x + 4, size.height - 6),
            Alignment.bottomLeft);
      }
    }
    for (var db = 0; db > model.floorDb; db -= 12) {
      final y = _y(db.toDouble(), size).roundToDouble();
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), db == 0 ? _strong : _grid);
      if (db % 24 == 0) _label(i++).paint(canvas, '$db', look.label, Offset(8, y + 2));
    }
  }

  @override
  bool shouldRepaint(SpectrumPainter old) => old.model != model || old.look != look || old.compact != compact;
}
