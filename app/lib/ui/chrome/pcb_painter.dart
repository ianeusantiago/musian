import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../theme/musian_palette.dart';

const double kPcbGrid = 12;

class PcbLayout {
  const PcbLayout(this.traces, this.vias, this.chips);
  final List<List<Offset>> traces;
  final List<Offset> vias;
  final List<Rect> chips;
}

/// Deterministic procedural board (port of mockup v4 `drawPCB`).
PcbLayout generatePcb(Size size, int seed) {
  const g = kPcbGrid;
  final r = math.Random(seed);
  final w = size.width, h = size.height;
  final gx = math.max(1, (w / g).floor()), gy = math.max(1, (h / g).floor());

  final chips = <Rect>[];
  for (var i = 0; i < 9; i++) {
    final cw = (3 + r.nextInt(6)) * g, ch = (2 + r.nextInt(4)) * g;
    final x = r.nextInt(gx) * g, y = r.nextInt(gy) * g;
    chips.add(Rect.fromLTWH(x, y, cw, ch));
  }

  final traces = <List<Offset>>[];
  final vias = <Offset>[];
  for (var i = 0; i < 70; i++) {
    var x = r.nextInt(gx) * g, y = r.nextInt(gy) * g;
    var dir = r.nextInt(8);
    final pts = <Offset>[Offset(x, y)];
    final segs = 2 + r.nextInt(5);
    for (var k = 0; k < segs; k++) {
      final len = (2 + r.nextInt(12)) * g;
      final a = dir * math.pi / 4;
      final nx = x + math.cos(a).round() * len;
      final ny = y + math.sin(a).round() * len;
      // Skip segments that would leave the board; keep 45-degree geometry.
      if (nx >= 0 && nx <= w && ny >= 0 && ny <= h) {
        x = nx;
        y = ny;
        pts.add(Offset(x, y));
      }
      dir = (dir + (r.nextBool() ? 1 : 7)) % 8;
      if (r.nextDouble() < .4) dir = (dir + (r.nextBool() ? 1 : 7)) % 8;
    }
    traces.add(pts);
    vias.add(Offset(x, y));
  }
  return PcbLayout(traces, vias, chips);
}

ui.Picture paintPcb(PcbLayout l, Size size, MusianPalette p) {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final trace = Paint()
    ..color = p.pcbTrace
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final copper = Paint()..color = p.pcbCopper;
  final chipFill = Paint()..color = p.pcbTrace.withValues(alpha: .08);
  for (final chip in l.chips) {
    c.drawRect(chip, chipFill);
    c.drawRect(chip.deflate(.5), trace..strokeWidth = 1);
    for (var k = kPcbGrid / 2; k < chip.width; k += kPcbGrid / 2) {
      c.drawRect(Rect.fromLTWH(chip.left + k - 1, chip.top - 4, 2, 4), copper);
      c.drawRect(Rect.fromLTWH(chip.left + k - 1, chip.bottom, 2, 4), copper);
    }
  }
  for (var i = 0; i < l.traces.length; i++) {
    final pts = l.traces[i];
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final q in pts.skip(1)) {
      path.lineTo(q.dx, q.dy);
    }
    trace.strokeWidth = i % 5 == 0 ? 2.2 : 1.2;
    c.drawPath(path, trace);
    final v = l.vias[i];
    c.drawCircle(v, i.isEven ? 3 : 2, copper);
    if (i % 2 == 1) {
      c.drawCircle(
          v,
          5,
          Paint()
            ..color = p.pcbCopper
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }
  return rec.endRecording();
}

/// Paints the procedural board once per (size, seed, palette) into a cached
/// picture; repaints only blit it.
class PcbBackground extends StatefulWidget {
  const PcbBackground({super.key, this.opacity = .85});
  final double opacity;

  @override
  State<PcbBackground> createState() => _PcbBackgroundState();
}

class _PcbBackgroundState extends State<PcbBackground> {
  ui.Picture? _pic;
  Object? _key;

  @override
  void dispose() {
    _pic?.dispose();
    super.dispose();
  }

  ui.Picture _picture(Size size, MusianPalette p) {
    final key = (size, p.pcbSeed, p.pcbTrace, p.pcbCopper);
    if (_key != key) {
      _pic?.dispose();
      _pic = paintPcb(generatePcb(size, p.pcbSeed), size, p);
      _key = key;
    }
    return _pic!;
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return IgnorePointer(
      child: Opacity(
        opacity: widget.opacity,
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (_, box) {
              final size = box.biggest;
              if (!size.isFinite || size.isEmpty) return const SizedBox();
              return CustomPaint(
                size: size,
                painter: _PicPainter(_picture(size, p)),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PicPainter extends CustomPainter {
  _PicPainter(this.pic);
  final ui.Picture pic;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPicture(pic);
  @override
  bool shouldRepaint(_PicPainter old) => old.pic != pic;
}
