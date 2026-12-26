import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import 'look.dart';

/// Columns on screen, one per 1/60 s: 8.5 s.
const kSpectrogramColumns = 512;
const _tileWidth = 32;
const _tiles = kSpectrogramColumns ~/ _tileWidth + 1; // one more to scroll through

/// Espectrograma: the spectrum of each moment as a column of colour. The
/// columns live in narrow images; a frame only uploads the one it writes to.
class SpectrogramModel extends VisualModel {
  SpectrogramModel(super.point, {this.fft = 4096, this.floorDb = -90});
  int fft;
  double floorDb;

  static const _total = _tiles * _tileWidth;

  /// Levels 0..255 by column (a ring) and bin.
  final _levels = Uint8List(_total * kSpectrumBins);

  /// Columns written so far; the newest is columns - 1.
  int columns = 0;
  int _loudColumn = -kSpectrogramColumns;
  double _due = 0;
  Uint32List? _ramp;
  final _images = List<ui.Image?>.filled(_tiles, null);
  final _busy = List.filled(_tiles, false), _stale = List.filled(_tiles, true);
  bool _disposed = false;

  @override
  int get fftSize => fft;

  int levelAt(int column, int bin) => _levels[column % _total * kSpectrumBins + bin];

  @override
  bool onFrame(VisualFrame f, double dt) {
    final s = f.spectra[fft];
    _due = math.min(_due + dt * 60, 12);
    final n = _due.floor();
    _due -= n;
    final loud = s != null;
    if (n == 0) return loud || columns - _loudColumn <= kSpectrogramColumns;
    if (!loud && columns - _loudColumn > kSpectrogramColumns) return false; // blank already
    for (var k = 0; k < n; k++) {
      final at = columns % _total * kSpectrumBins;
      for (var b = 0; b < kSpectrumBins; b++) {
        _levels[at + b] = s == null ? 0 : ((s[b] - floorDb) / -floorDb * 255).round().clamp(0, 255);
      }
      _stale[columns % _total ~/ _tileWidth] = true;
      if (loud) _loudColumn = columns;
      columns++;
    }
    _upload();
    notifyListeners();
    return true;
  }

  /// Colours by level, for the theme on screen.
  void useRamp(Uint32List ramp) {
    if (identical(ramp, _ramp)) return;
    _ramp = ramp;
    _stale.fillRange(0, _tiles, true);
    _upload();
  }

  void _upload() {
    final ramp = _ramp;
    if (ramp == null) return;
    for (var t = 0; t < _tiles; t++) {
      if (!_stale[t] || _busy[t]) continue;
      _stale[t] = false;
      _busy[t] = true;
      final px = Uint32List(_tileWidth * kSpectrumBins);
      for (var x = 0; x < _tileWidth; x++) {
        final at = (t * _tileWidth + x) * kSpectrumBins;
        for (var b = 0, i = (kSpectrumBins - 1) * _tileWidth + x; b < kSpectrumBins; b++, i -= _tileWidth) {
          px[i] = ramp[_levels[at + b]];
        }
      }
      ui.decodeImageFromPixels(px.buffer.asUint8List(), _tileWidth, kSpectrumBins, ui.PixelFormat.rgba8888, (image) {
        if (_disposed) return image.dispose();
        _images[t]?.dispose();
        _images[t] = image;
        _busy[t] = false;
        if (_stale[t]) _upload();
        notifyListeners();
      });
    }
  }

  @override
  void clear() {
    _levels.fillRange(0, _levels.length, 0);
    _loudColumn = columns - kSpectrogramColumns - 1;
    _stale.fillRange(0, _tiles, true);
    _upload();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final i in _images) {
      i?.dispose();
    }
    super.dispose();
  }
}

/// White glass to deep purple, or dark glass through purple to white.
Uint32List spectrogramRamp(bool dark) => dark ? _darkRamp : _lightRamp;
final _darkRamp = _makeRamp(const [
  (0, Color(0x00753BBD)), (.18, Color(0x66421A78)), (.45, Color(0xFF6A2FB8)), //
  (.7, Color(0xFFA874F2)), (.88, Color(0xFFDCCBFF)), (1, Color(0xFFFFFFFF)),
]);
final _lightRamp = _makeRamp(const [
  (0, Color(0x00B287EA)), (.18, Color(0x59CDB0F2)), (.45, Color(0xFFB48BEC)), //
  (.7, Color(0xFF7E3FD0)), (.88, Color(0xFF4C1391)), (1, Color(0xFF2A0660)),
]);

/// Premultiplied RGBA, as images hold it.
Uint32List _makeRamp(List<(double, Color)> stops) {
  final out = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    final v = i / 255;
    var k = 1;
    while (stops[k].$1 < v) {
      k++;
    }
    final (a, ca) = stops[k - 1];
    final (b, cb) = stops[k];
    final c = Color.lerp(ca, cb, (v - a) / (b - a))!;
    int ch(double x) => (x * c.a * 255).round();
    out[i] = ch(c.r) | ch(c.g) << 8 | ch(c.b) << 16 | (c.a * 255).round() << 24;
  }
  return out;
}

class SpectrogramPainter extends CustomPainter {
  SpectrogramPainter(this.model, this.look) : super(repaint: model) {
    model.useRamp(spectrogramRamp(look.dark));
  }
  final SpectrogramModel model;
  final VisualLook look;
  // No soft edges: they would show where two images meet.
  final _paint = Paint()
    ..filterQuality = FilterQuality.low
    ..isAntiAlias = false;
  late final _grid = Paint()..color = look.grid;
  final _labels = List.generate(7, (_) => LiveText(size: 9));

  @override
  void paint(Canvas canvas, Size size) {
    final column = size.width / kSpectrogramColumns;
    final first = model.columns - kSpectrogramColumns;
    // The newest column is at the right edge.
    for (var t = (first / _tileWidth).floor(); t * _tileWidth < model.columns; t++) {
      if (t < 0) continue;
      final image = model._images[t % _tiles];
      if (image == null) continue;
      final end = math.min((t + 1) * _tileWidth, model.columns), from = math.max(first, t * _tileWidth);
      canvas.drawImageRect(
          image,
          Rect.fromLTRB((from - t * _tileWidth).toDouble(), 0, (end - t * _tileWidth).toDouble(), kSpectrumBins.toDouble()),
          Rect.fromLTRB((from - first) * column, 0, (end - first) * column, size.height),
          _paint);
    }
    var i = 0;
    for (final hz in const [100, 1000, 10000]) {
      final y = (1 - binOfHz(hz.toDouble()) / (kSpectrumBins - 1)) * size.height;
      canvas.drawRect(Rect.fromLTWH(0, y.roundToDouble(), size.width, 1), _grid);
      _labels[i++].chip(canvas, hz >= 1000 ? '${hz ~/ 1000}k' : '$hz', look,
          Offset(9, y.clamp(9, math.max(9, size.height - 9))), Alignment.centerLeft);
    }
    for (var s = 2; s <= 8; s += 2) {
      final x = size.width - s * 60 * column;
      if (x < 24 || (x < 50 && size.height < 150)) continue; // the frequencies are there
      _labels[i++].chip(canvas, '-$s s', look, Offset(x, size.height - 7), Alignment.bottomCenter);
    }
  }

  @override
  bool shouldRepaint(SpectrogramPainter old) => old.model != model || old.look != look;
}

