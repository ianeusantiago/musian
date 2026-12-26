import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/visuals.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart' show WindowKind;

/// Colours of the visual screens: white glass with purple light, or dark glass
/// with phosphor.
class VisualLook {
  const VisualLook._({
    required this.dark,
    required this.top,
    required this.bottom,
    required this.grid,
    required this.gridStrong,
    required this.label,
    required this.line,
    required this.soft,
    required this.glow,
    required this.fillTop,
    required this.fillBottom,
    required this.hot,
    required this.chip,
  });

  final bool dark;
  final Color top, bottom, grid, gridStrong, label, line, soft, glow, fillTop, fillBottom;

  /// Over 0 dBFS.
  final Color hot;

  /// Pane behind a label on a busy picture; seen on the empty screen too.
  final Color chip;

  /// Light gathered at the bottom of the glass, at its strongest.
  Color get pool => dark ? const Color(0x55753BBD) : const Color(0x3D9A5BEF);

  static const light = VisualLook._(
    dark: false,
    top: Color(0xFFFFFFFF),
    bottom: Color(0xFFEFE6FB),
    grid: Color(0x18753BBD),
    gridStrong: Color(0x38753BBD),
    label: Color(0xFF5F4F7C),
    line: Color(0xFF6A2BB8),
    soft: Color(0xFFB287EA),
    glow: Color(0x2E9A4DF5),
    fillTop: Color(0xB88E4FE0),
    fillBottom: Color(0x1FA77BE8),
    hot: Color(0xFFE0442F),
    chip: Color(0xE6E6D8FA),
  );
  static const smoke = VisualLook._(
    dark: true,
    top: Color(0xFF211A31),
    bottom: Color(0xFF110D1A),
    grid: Color(0x16C9B6FF),
    gridStrong: Color(0x33C9B6FF),
    label: Color(0xFFA89CC4),
    line: Color(0xFFE2D6FF),
    soft: Color(0xFF9A6BE6),
    glow: Color(0x509A4DF5),
    fillTop: Color(0xD18C50E6),
    fillBottom: Color(0x1F753BBD),
    hot: Color(0xFFFF5A44),
    chip: Color(0xD93A2A5C),
  );

  /// The toolbar's own dark screen, the same in both themes.
  static VisualLook of(BuildContext context) =>
      Theme.of(context).extension<MusianPalette>()!.base.computeLuminance() < .3 ? smoke : light;
}

/// Lines of light: a wide faint stroke under a thin bright one (no blur, which
/// the raster thread would pay for in every frame).
class LightPen {
  LightPen(Color line, Color glow, {double width = 1.6})
      : core = _stroke(line, width),
        halo = _stroke(glow, width * 4.5);
  final Paint core, halo;

  static Paint _stroke(Color c, double w) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  void points(Canvas c, Float32List xy) => c
    ..drawRawPoints(ui.PointMode.polygon, xy, halo)
    ..drawRawPoints(ui.PointMode.polygon, xy, core);

  void path(Canvas c, Path p) => c
    ..drawPath(p, halo)
    ..drawPath(p, core);
}

/// Text laid out again only when it changes.
class LiveText {
  LiveText({this.size = 10, this.weight = FontWeight.w400});
  double size;
  final FontWeight weight;
  double? _size;
  String? _text;
  Color? _color;
  final _tp = TextPainter(textDirection: TextDirection.ltr);

  TextPainter layout(String text, Color color) {
    if (text != _text || color != _color || size != _size) {
      _size = size;
      _text = text;
      _color = color;
      _tp
        ..text = TextSpan(text: text, style: musianMono.copyWith(fontSize: size, height: 1.1, color: color, fontWeight: weight))
        ..layout();
    }
    return _tp;
  }

  /// [align]: which part of the text is at [at] (-1 left/top, 1 right/bottom).
  void paint(Canvas c, String text, Color color, Offset at, [Alignment align = Alignment.topLeft]) {
    final t = layout(text, color);
    _put(c, t, at - Offset((align.x + 1) / 2 * t.width, (align.y + 1) / 2 * t.height));
  }

  /// Tests: what was written, and where.
  @visibleForTesting
  static List<({String text, Rect box})>? painted;

  void _put(Canvas c, TextPainter t, Offset at) {
    painted?.add((text: _text!, box: at & t.size));
    t.paint(c, at);
  }

  /// The same on a small pane, over a busy picture.
  void chip(Canvas c, String text, VisualLook look, Offset at, [Alignment align = Alignment.topLeft]) {
    final t = layout(text, look.line);
    final p = at - Offset((align.x + 1) / 2 * t.width, (align.y + 1) / 2 * t.height);
    final r = RRect.fromRectAndRadius((p & t.size).inflate(3), const Radius.circular(4));
    c
      ..drawRRect(r, Paint()..color = look.chip)
      ..drawRRect(
          r.deflate(.5),
          Paint()
            ..style = PaintingStyle.stroke
            ..color = look.gridStrong);
    _put(c, t, p);
  }

  void dispose() => _tp.dispose();
}

/// Puts [model] on the hub while it can be seen: mounted, its window open, not
/// minimised nor covered ([window] null: a view of the shell itself).
class VisualView extends ConsumerStatefulWidget {
  const VisualView({super.key, required this.model, required this.window, required this.child, this.overAll = false});
  final VisualModel model;
  final WindowKind? window;

  /// Above everything (the scenes): always seen.
  final bool overAll;
  final Widget child;

  @override
  ConsumerState<VisualView> createState() => _VisualViewState();
}

class _VisualViewState extends ConsumerState<VisualView> {
  late final VisualHub _hub = ref.read(visualHubProvider);
  ProviderSubscription<bool>? _sub;
  bool _on = false;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  void _follow() {
    _sub?.close();
    _sub = null;
    if (widget.overAll) return _set(true);
    _sub = ref.listenManual(visualShownProvider(widget.window), (_, v) => _set(v), fireImmediately: true);
  }

  void _set(bool on) {
    if (on == _on) return;
    _on = on;
    on ? _hub.add(widget.model) : _hub.remove(widget.model);
  }

  @override
  void didUpdateWidget(VisualView old) {
    super.didUpdateWidget(old);
    if (old.model != widget.model && _on) {
      _hub
        ..add(widget.model) // first: the point stays watched
        ..remove(old.model);
    }
    if (old.window != widget.window || old.overAll != widget.overAll) _follow();
  }

  @override
  void dispose() {
    _sub?.close();
    if (_on) _hub.remove(widget.model);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Calls [poll] twice a second while it can be seen, as [VisualView] does.
class SlowView extends ConsumerStatefulWidget {
  const SlowView({super.key, required this.window, required this.poll, required this.child, this.detail = false});
  final WindowKind? window;
  final VoidCallback poll;

  /// Needs the cost of each channel, insert and effect.
  final bool detail;
  final Widget child;

  @override
  ConsumerState<SlowView> createState() => _SlowViewState();
}

class _SlowViewState extends ConsumerState<SlowView> {
  late final VisualHub _hub = ref.read(visualHubProvider);
  bool _on = false;

  void _poll() {
    if (mounted) widget.poll();
  }

  void _set(bool on) {
    if (on == _on) return;
    _on = on;
    on ? _hub.addSlow(_poll) : _hub.removeSlow(_poll);
    if (widget.detail) _hub.detail = on;
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(visualShownProvider(widget.window), (_, v) => _set(v), fireImmediately: true);
  }

  @override
  void dispose() {
    _set(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A glass display: a lit pane, [child] in it, a rim
/// and a sheen on top. All but [child] is painted once.
class GlassScreen extends StatelessWidget {
  const GlassScreen({super.key, required this.child, this.radius = 10});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final look = VisualLook.of(context);
    final r = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: r,
      child: Stack(fit: StackFit.expand, children: [
        RepaintBoundary(
          child: Stack(fit: StackFit.expand, children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [look.top, look.bottom],
                ),
              ),
            ),
            CustomPaint(painter: _Pool(look)),
          ]),
        ),
        RepaintBoundary(child: child),
        IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _Sheen(look, radius)))),
      ]),
    );
  }
}

/// Light gathered in the plastic, under the picture.
class _Pool extends CustomPainter {
  _Pool(this.look);
  final VisualLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas.drawRect(
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0, 1.25),
            radius: 1.1,
            colors: [look.pool, const Color(0x00753BBD)],
          ).createShader(r));
  }

  @override
  bool shouldRepaint(_Pool old) => old.look != look;
}

class _Sheen extends CustomPainter {
  _Sheen(this.look, this.radius);
  final VisualLook look;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size, rr = RRect.fromRectAndRadius(r, Radius.circular(radius));
    // Thicker at the edge: purple gathers there.
    canvas.drawRRect(
        rr.deflate(4),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 9
          ..color = look.dark ? const Color(0x40753BBD) : const Color(0x2B8A45E0)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    // Reflection along the top.
    final top = Rect.fromLTWH(0, 0, size.width, (size.height * .2).clamp(6, 46));
    canvas.drawRect(
        top,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(look.dark ? 0x1CFFFFFF : 0x40FFFFFF), const Color(0x00FFFFFF)],
          ).createShader(top));
    canvas
      ..drawRRect(
          rr.deflate(.75),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = look.dark ? const Color(0x8C9A6BE6) : const Color(0x80A06BE8))
      ..drawRRect(
          rr.deflate(2),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(look.dark ? 0x59FFFFFF : 0xF2FFFFFF), const Color(0x00FFFFFF), Color(look.dark ? 0x1FFFFFFF : 0x80FFFFFF)],
              stops: const [0, .5, 1],
            ).createShader(r));
  }

  @override
  bool shouldRepaint(_Sheen old) => old.look != look || old.radius != radius;
}
