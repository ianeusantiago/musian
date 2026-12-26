import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

enum KnobColor { yellow, orange, purple, white }

/// Flat, top-down rotary knob. Vertical drag: 200 px = full range
/// (Shift = fine x0.1). Double-tap resets; scroll wheel steps 2 %.
class Knob extends StatelessWidget {
  const Knob({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.defaultValue = 0.5,
    this.color = KnobColor.white,
    this.label,
    this.size = 28,
    this.automated = false,
  });

  /// An automation clip drives this parameter: a small marker is shown.
  final bool automated;

  final double value;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final double defaultValue;
  final KnobColor color;
  final String? label;
  final double size;

  static const double _dragPixels = 200;
  static const double _minAngle = -135 * math.pi / 180;
  static const double _maxAngle = 135 * math.pi / 180;

  /// Indicator angle (radians) for a normalized value in 0..1.
  static double angleFor(double normalized) =>
      _minAngle + (_maxAngle - _minAngle) * normalized.clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final norm = max == min ? 0.0 : (value - min) / (max - min);
    final knob = _KnobGestures(
      knob: this,
      child: SizedBox(
        width: size,
        height: size,
        child: automated
            ? Stack(clipBehavior: Clip.none, children: [
                Positioned.fill(child: CustomPaint(painter: KnobPainter(norm, color))),
                const Positioned(right: -2, top: -2, child: AutomatedMark()),
              ])
            : CustomPaint(painter: KnobPainter(norm, color)),
      ),
    );
    return _withLabel(knob);
  }

  Widget _withLabel(Widget knob) {
    if (label == null) return knob;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        knob,
        const SizedBox(height: 3),
        Text(
          label!.toUpperCase(),
          style: const TextStyle(
              fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

/// Small purple dot on a control driven by an automation clip.
class AutomatedMark extends StatelessWidget {
  const AutomatedMark({super.key, this.size = 6});
  final double size;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: const Color(0xFFB06CFF),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFF2A1240), width: 1),
          ),
        ),
      );
}

class _KnobGestures extends StatefulWidget {
  const _KnobGestures({required this.knob, required this.child});
  final Knob knob;
  final Widget child;
  @override
  State<_KnobGestures> createState() => _KnobGesturesState();
}

class _KnobGesturesState extends State<_KnobGestures> {
  // Tracks the latest emitted value so several pointer events per frame
  // accumulate correctly before the parent rebuilds.
  late double _value = widget.knob.value;

  @override
  void didUpdateWidget(_KnobGestures old) {
    super.didUpdateWidget(old);
    _value = widget.knob.value;
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.knob;
    final range = k.max - k.min;
    void set(double v) {
      _value = v.clamp(k.min, k.max);
      k.onChanged(_value);
    }

    return Listener(
      onPointerMove: (e) {
        final fine = HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1.0;
        set(_value - e.localDelta.dy / Knob._dragPixels * range * fine);
      },
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && e.scrollDelta.dy != 0) {
          final dir = e.scrollDelta.dy < 0 ? 1 : -1;
          set(_value + dir * 0.02 * range);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: () => set(k.defaultValue),
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeUpDown,
          child: widget.child,
        ),
      ),
    );
  }
}

class KnobPainter extends CustomPainter {
  KnobPainter(this.normalized, this.color);
  final double normalized;
  final KnobColor color;

  static (Color, Color) _colors(KnobColor c) => switch (c) {
        KnobColor.yellow => (const Color(0xFFF6C933), const Color(0xFFA87900)),
        KnobColor.orange => (const Color(0xFFFF7A2A), const Color(0xFFA83E00)),
        KnobColor.purple => (
            const Color.fromRGBO(150, 80, 240, .75),
            const Color.fromRGBO(70, 10, 140, .9)
          ),
        KnobColor.white => (const Color(0xFFE9E4F2), const Color(0xFF9C90B5)),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final (c, d) = _colors(color);

    // Soft drop shadow.
    canvas.drawCircle(
      center.translate(0, 2),
      r,
      Paint()
        ..color = const Color.fromRGBO(20, 0, 40, .4)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );

    // Flat face: highlight at 35% / 30%.
    final rect = Rect.fromCircle(center: center, radius: r);
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.4),
          radius: 1.0,
          colors: [const Color(0xFFFFFFFF), c, d],
          stops: const [0, 0.35, 1],
        ).createShader(rect),
    );

    // Subtle inset top highlight.
    canvas.save();
    canvas.clipPath(Path()..addOval(rect));
    canvas.drawCircle(
      center.translate(0, 1),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color.fromRGBO(255, 255, 255, .35),
    );
    canvas.restore();

    // Indicator line (0 angle = straight up).
    final a = Knob.angleFor(normalized);
    final dir = Offset(math.sin(a), -math.cos(a));
    canvas.drawLine(
      center + dir * (r * 0.25),
      center + dir * (r * 0.82),
      Paint()
        ..color = const Color(0xFF2A1240)
        ..strokeWidth = math.max(1.5, r * 0.14)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(KnobPainter o) =>
      o.normalized != normalized || o.color != color;
}
