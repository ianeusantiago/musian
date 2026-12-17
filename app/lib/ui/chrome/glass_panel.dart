import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_palette.dart';
import '../../theme/settings.dart';

// Saturation 2.2 colour matrix (Rec.709 luma weights).
List<double> _saturation(double s) {
  const r = .2126, g = .7152, b = .0722;
  final i = 1 - s;
  return [
    r * i + s, g * i, b * i, 0, 0, //
    r * i, g * i + s, b * i, 0, 0,
    r * i, g * i, b * i + s, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// Translucent purple plastic chrome (mockup v4 `.glass`).
class GlassPanel extends ConsumerWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.radius = BorderRadius.zero,
  });

  final Widget child;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final k = ref.watch(settingsProvider.select((s) => s.glassIntensity));

    final body = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [p.glassTop, p.glassBottom],
        ),
      ),
      child: CustomPaint(
        foregroundPainter: _GlassEdges(radius),
        child: child,
      ),
    );

    if (k <= 0) return ClipRRect(borderRadius: radius, child: body);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.compose(
          outer: ui.ColorFilter.matrix(_saturation(2.2)),
          inner: ui.ImageFilter.blur(sigmaX: 3 * k, sigmaY: 3 * k),
        ),
        child: body,
      ),
    );
  }
}

class _GlassEdges extends CustomPainter {
  _GlassEdges(this.radius);
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = radius.toRRect(rect);
    canvas.save();
    canvas.clipRRect(rr);

    // Diagonal sheen + top specular wash (::after).
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x59FFFFFF), Color(0x14FFFFFF), Color(0x00FFFFFF)],
          stops: [0, .18, .4],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment(-1, -.2),
          end: Alignment(1, .2),
          colors: [Color(0x00FFFFFF), Color(0x2EFFFFFF), Color(0x00FFFFFF)],
          stops: [.55, .62, .70],
        ).createShader(rect),
    );

    // Inner soft glow (inset 0 0 26px) and hairline rim.
    canvas.drawRRect(
      rr.inflate(13),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 26
        ..color = const Color(0x8C370078)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 13),
    );
    canvas.drawRRect(
      rr.deflate(1),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xE6BE78FF),
    );
    // Inner dark bottom edge.
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - 2, size.width, 2),
      Paint()..color = const Color(0xB31E0046),
    );
    // 1px top highlight.
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, 1),
      Paint()..color = const Color(0xB3FFFFFF),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassEdges old) => old.radius != radius;
}
