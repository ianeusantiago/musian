import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/project_state.dart';
import '../../state/recording.dart';
import '../../state/shortcuts.dart';
import '../../state/visuals.dart';
import '../../theme/musian_theme.dart';
import '../chrome/glass_panel.dart';
import '../chrome/pcb_painter.dart';
import 'look.dart';

/// What the scenes follow of Master: bands 0..1, beats and a time that runs
/// with the energy, so everything stands still in silence.
class SceneModel extends VisualModel {
  SceneModel([super.point = kMasterPoint]);

  double bass = 0, mid = 0, high = 0, beat = 0, time = 0;

  /// The spectrum in [bandCount] parts, 0..1.
  static const bandCount = 48;
  final bands = Float32List(bandCount);
  double _slowBass = 0;

  @override
  int get fftSize => 2048;

  static double _lit(double db) => ((db + 54) / 48).clamp(0.0, 1.0);

  static double _band(Float32List s, double lo, double hi) {
    var sum = 0.0;
    final a = binOfHz(lo).round(), b = binOfHz(hi).round();
    for (var k = a; k < b; k++) {
      sum += _lit(s[k] + 3 * math.max(0, math.log(hzOfBin(k.toDouble()) / 200) / math.ln2));
    }
    return sum / (b - a);
  }

  /// Up fast, down gently; exactly 0 in the end.
  static double _go(double now, double to, double dt) {
    final v = now + (to - now) * (1 - math.exp(-dt / (to > now ? .03 : .22)));
    return v < .002 && to == 0 ? 0 : v;
  }

  @override
  bool onFrame(VisualFrame f, double dt) {
    final s = f.spectra[2048];
    final b = s == null ? 0.0 : _band(s, 20, 120);
    // A jump over the running average is a beat.
    if (b > _slowBass + .12 && beat < .5) beat = 1;
    _slowBass = _go(_slowBass, b, dt / 3);
    beat = beat * math.exp(-dt / .18);
    if (beat < .002) beat = 0;
    bass = _go(bass, b, dt);
    mid = _go(mid, s == null ? 0 : _band(s, 200, 2000), dt);
    high = _go(high, s == null ? 0 : _band(s, 3000, 14000), dt);
    var moving = bass > 0 || mid > 0 || high > 0 || beat > 0;
    for (var k = 0; k < bandCount; k++) {
      final lo = 30 * math.pow(400, k / bandCount).toDouble(), hi = 30 * math.pow(400, (k + 1) / bandCount).toDouble();
      bands[k] = _go(bands[k], s == null ? 0 : _band(s, lo, math.max(hi, lo * 1.06)), dt);
      if (bands[k] > 0) moving = true;
    }
    final energy = math.max(bass, math.max(mid, high));
    time += dt * math.min(1, energy * 4) * (.7 + 1.3 * energy);
    notifyListeners();
    return moving;
  }

  @override
  void clear() {
    bass = mid = high = beat = _slowBass = 0;
    bands.fillRange(0, bandCount, 0);
    notifyListeners();
  }
}

/// A scene as large as its box.
class SceneView extends StatefulWidget {
  const SceneView({super.key, required this.scene, required this.model});
  final int scene;
  final SceneModel model;

  @override
  State<SceneView> createState() => _SceneViewState();
}

/// The compiled Líquido, loaded once. Null: the drawn stand-in shows.
Future<ui.FragmentProgram?>? _liquid;
ui.FragmentProgram? _liquidNow;
Future<ui.FragmentProgram?> loadLiquid() => _liquid ??= ui.FragmentProgram.fromAsset('shaders/liquid.frag')
    .then<ui.FragmentProgram?>((p) => _liquidNow = p)
    .catchError((Object _) => null);

class _SceneViewState extends State<SceneView> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    if (_liquidNow case final p?) {
      _shader = p.fragmentShader();
    } else {
      loadLiquid().then((p) {
        if (p != null && mounted) setState(() => _shader = p.fragmentShader());
      });
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = VisualLook.of(context), m = widget.model;
    return RepaintBoundary(
      child: switch (widget.scene) {
        0 => CustomPaint(size: Size.infinite, painter: _LiquidPainter(m, look, _shader)),
        1 => _BoardScene(model: m, look: look),
        _ => CustomPaint(size: Size.infinite, painter: _RingsPainter(m, look)),
      },
    );
  }
}

class _LiquidPainter extends CustomPainter {
  _LiquidPainter(this.model, this.look, this.shader) : super(repaint: model);
  final SceneModel model;
  final VisualLook look;
  final ui.FragmentShader? shader;

  @override
  void paint(Canvas canvas, Size size) {
    final m = model, r = Offset.zero & size;
    if (shader case final s?) {
      var k = 0;
      for (final v in [size.width, size.height, m.time + 3, m.bass, m.mid, m.high, m.beat, look.dark ? 1.0 : 0.0]) {
        s.setFloat(k++, v);
      }
      canvas.drawRect(r, Paint()..shader = s);
      return;
    }
    // No shader on this machine: plain drops.
    canvas.drawRect(r, Paint()..color = look.bottom);
    final u = size.shortestSide / 2, c = r.center;
    for (var i = 0; i < 8; i++) {
      final a = i * .9 + m.time * (.16 + .035 * i), reach = i == 0 ? 0.0 : u * (.55 + .16 * m.mid);
      final at = c + Offset(math.cos(a) * reach * 1.3, math.sin(a * 1.13) * reach * .86);
      final rad = u * (i == 0 ? .3 + .15 * m.bass : .11 + .05 * m.mid);
      canvas.drawCircle(
          at,
          rad,
          Paint()
            ..shader = RadialGradient(center: const Alignment(-.35, -.45), colors: [
              Colors.white.withValues(alpha: .9), look.soft.withValues(alpha: .75), look.fillTop, //
            ], stops: const [0, .35, 1]).createShader(Rect.fromCircle(center: at, radius: rad)));
    }
  }

  @override
  bool shouldRepaint(_LiquidPainter old) => old.shader != shader || old.look != look || old.model != model;
}

/// Placa: the board itself, its traces carrying the music.
class _BoardScene extends StatefulWidget {
  const _BoardScene({required this.model, required this.look});
  final SceneModel model;
  final VisualLook look;

  @override
  State<_BoardScene> createState() => _BoardSceneState();
}

class _BoardSceneState extends State<_BoardScene> {
  _Board? _board;
  Size _size = Size.zero;
  int? _seed;
  Timer? _again;

  void _make(Size size, MusianPalette p) {
    _board?.picture.dispose();
    _board = _Board(size, p);
    _size = size;
    _seed = p.pcbSeed;
  }

  @override
  void dispose() {
    _again?.cancel();
    _board?.picture.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return LayoutBuilder(builder: (context, c) {
      final size = c.biggest;
      if (size.isEmpty) return const SizedBox();
      if (_board == null || _seed != p.pcbSeed) {
        _make(size, p);
      } else if (_size != size) {
        // While the window is being resized the old one is stretched.
        _again?.cancel();
        _again = Timer(const Duration(milliseconds: 250), () => setState(() => _make(size, p)));
      } else {
        _again?.cancel();
      }
      Widget fitted(Widget w) => FittedBox(fit: BoxFit.fill, child: SizedBox.fromSize(size: _size, child: w));
      return Stack(fit: StackFit.expand, children: [
        fitted(RepaintBoundary(child: CustomPaint(painter: _BoardBase(_board!, widget.look)))),
        fitted(CustomPaint(painter: _PulsePainter(widget.model, widget.look, _board!))),
        IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _PlasticPainter(widget.look)))),
      ]);
    });
  }
}

/// Tests: boards made so far.
@visibleForTesting
int debugBoardsMade = 0;

class _Board {
  factory _Board(Size size, MusianPalette p) {
    debugBoardsMade++;
    // Drawn at 1.9 times the size of the chrome's board.
    const zoom = 1.9;
    final small = size / zoom;
    final l = generatePcb(small, p.pcbSeed);
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(zoom);
    final pic = paintPcb(l, small, p);
    c.drawPicture(pic);
    pic.dispose();
    final traces = [
      for (final t in l.traces)
        if (t.length > 1) [for (final o in t) o * zoom],
    ];
    // Low notes on the long traces.
    traces.sort((a, b) => _length(b).compareTo(_length(a)));
    return _Board._(rec.endRecording(), [for (final t in traces) _Trace(t)],
        [for (final r in l.chips) Rect.fromLTRB(r.left * zoom, r.top * zoom, r.right * zoom, r.bottom * zoom)]);
  }
  _Board._(this.picture, this.traces, this.chips);

  static double _length(List<Offset> t) {
    var d = 0.0;
    for (var i = 1; i < t.length; i++) {
      d += (t[i] - t[i - 1]).distance;
    }
    return d;
  }

  final ui.Picture picture;
  final List<_Trace> traces;
  final List<Rect> chips;
}

class _Trace {
  _Trace(List<Offset> pts) : end = pts.last {
    final p = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final o in pts.skip(1)) {
      p.lineTo(o.dx, o.dy);
    }
    path = p;
    metric = p.computeMetrics().first;
  }
  late final Path path;
  late final ui.PathMetric metric;
  final Offset end;
}

class _BoardBase extends CustomPainter {
  _BoardBase(this.board, this.look);
  final _Board board;
  final VisualLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas
      ..drawRect(
          r,
          Paint()
            ..shader = RadialGradient(radius: .9, colors: look.dark
                ? const [Color(0xFF2B1F42), Color(0xFF100C18)]
                : const [Color(0xFFFFFFFF), Color(0xFFE6D9F8)]).createShader(r))
      ..drawPicture(board.picture);
  }

  @override
  bool shouldRepaint(_BoardBase old) => old.board != board || old.look != look;
}

class _PulsePainter extends CustomPainter {
  _PulsePainter(this.model, this.look, this.board) : super(repaint: model);
  final SceneModel model;
  final VisualLook look;
  final _Board board;

  final _lit = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  @override
  void paint(Canvas canvas, Size size) {
    final m = model;
    for (final (i, c) in board.chips.indexed) {
      final v = i.isEven ? m.bass : m.mid;
      if (v < .02) continue;
      final rr = RRect.fromRectAndRadius(c.inflate(1), const Radius.circular(4));
      canvas
        ..drawRRect(rr.inflate(7 + 7 * m.beat), Paint()..color = look.glow.withValues(alpha: .30 * v))
        ..drawRRect(rr.inflate(3), Paint()..color = look.glow.withValues(alpha: .45 * v))
        ..drawRRect(rr, Paint()..color = look.fillTop.withValues(alpha: .75 * v))
        ..drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromLTWH(c.left + 4, c.top + 3, c.width - 8, c.height * .3), const Radius.circular(3)),
            Paint()..color = Colors.white.withValues(alpha: .28 * v));
    }
    final n = board.traces.length;
    for (var i = 0; i < n; i++) {
      final level = m.bands[i * SceneModel.bandCount ~/ n], v = level * level * (3 - 2 * level);
      if (v < .02) continue;
      final t = board.traces[i], len = t.metric.length;
      // The whole trace warms up, a pulse runs along it.
      canvas.drawPath(
          t.path,
          _lit
            ..strokeWidth = 7
            ..color = look.glow.withValues(alpha: .5 * v));
      canvas.drawPath(
          t.path,
          _lit
            ..strokeWidth = 2.2
            ..color = look.soft.withValues(alpha: .25 + .6 * v));
      final run = len * .32 + 30, at = (m.time * (150 + 14 * (i % 7)) + i * 97) % (len + run) - run;
      final a = math.max(0.0, at), b = math.min(len, at + run);
      if (b > a) {
        final p = t.metric.extractPath(a, b);
        canvas
          ..drawPath(
              p,
              _lit
                ..strokeWidth = 8
                ..color = look.glow.withValues(alpha: .75 * v))
          ..drawPath(
              p,
              _lit
                ..strokeWidth = 3
                ..color = look.line.withValues(alpha: .4 + .6 * v));
      }
      final r = 4 + 7 * v;
      canvas
        ..drawCircle(t.end, r * 2, Paint()..color = look.glow.withValues(alpha: .5 * v))
        ..drawCircle(t.end, r, Paint()..color = look.fillTop)
        ..drawCircle(t.end - Offset(r * .3, r * .35), r * .32, Paint()..color = const Color(0xE6FFFFFF));
    }
  }

  @override
  bool shouldRepaint(_PulsePainter old) => old.model != model || old.look != look || old.board != board;
}

/// The sheet of plastic over the board.
class _PlasticPainter extends CustomPainter {
  _PlasticPainter(this.look);
  final VisualLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas
      ..drawRect(
          r,
          Paint()
            ..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [
              look.dark ? const Color(0x33753BBD) : const Color(0x1F9A5BEF), //
              const Color(0x00753BBD),
              look.dark ? const Color(0x4D4A12A0) : const Color(0x2E7A2FD0),
            ]).createShader(r))
      ..drawRect(
          r,
          Paint()
            ..shader = LinearGradient(begin: const Alignment(-1, -.7), end: const Alignment(1, .7), colors: [
              const Color(0x00FFFFFF), Color(look.dark ? 0x17FFFFFF : 0x73FFFFFF), const Color(0x00FFFFFF), //
              Color(look.dark ? 0x0DFFFFFF : 0x40FFFFFF), const Color(0x00FFFFFF),
            ], stops: const [.22, .30, .40, .44, .5]).createShader(r));
  }

  @override
  bool shouldRepaint(_PlasticPainter old) => old.look != look;
}

/// Anéis: rings of glass bent by the spectrum around a drop that beats.
class _RingsPainter extends CustomPainter {
  _RingsPainter(this.model, this.look) : super(repaint: model);
  final SceneModel model;
  final VisualLook look;

  static const _points = 120, _rings = 6;
  static final _dir = [
    for (var i = 0; i < _points; i++) Offset(math.sin(i * 2 * math.pi / _points), -math.cos(i * 2 * math.pi / _points)),
  ];
  final _r = Float32List(_points);
  final _pen = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round;

  Path _ring(Offset c, double shift) {
    final p = Path();
    // Through the middles: a smooth closed curve.
    Offset at(int i) => c + _dir[i % _points] * (_r[i % _points] + shift);
    var m = (at(0) + at(1)) / 2;
    p.moveTo(m.dx, m.dy);
    for (var i = 1; i <= _points; i++) {
      final a = at(i);
      m = (a + at(i + 1)) / 2;
      p.quadraticBezierTo(a.dx, a.dy, m.dx, m.dy);
    }
    return p..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = model, r = Offset.zero & size, c = r.center, u = size.shortestSide / 2;
    canvas.drawRect(
        r,
        Paint()
          ..shader = RadialGradient(radius: .85, colors: look.dark
              ? [Color.lerp(const Color(0xFF2B1B48), const Color(0xFF55289A), m.bass * .6)!, const Color(0xFF0F0B17)]
              : [const Color(0xFFFFFFFF), Color.lerp(const Color(0xFFEBE1FA), const Color(0xFFD9C3F7), m.bass)!]).createShader(r));
    for (var k = _rings - 1; k >= 0; k--) {
      final base = u * (.33 + .118 * k + .02 * m.beat * (k + 1));
      final spin = m.time * (k.isEven ? .22 : -.16) + k * .7;
      const n = SceneModel.bandCount;
      var top = 0.0;
      for (var i = 0; i < _points; i++) {
        // Bass above, treble below, the same on both sides.
        final a = (i / _points + spin / (2 * math.pi)) % 1.0;
        final at = (a < .5 ? a : 1 - a) * 2 * (n / _rings) + k * n / _rings;
        final j = at.floor().clamp(0, n - 1), v0 = m.bands[j], v1 = m.bands[math.min(n - 1, j + 1)];
        final v = v0 + (v1 - v0) * (at - at.floor());
        if (v > top) top = v;
        _r[i] = base + u * .030 * v * (1 + .8 * math.sin(i * 2 * math.pi / _points * (3 + k) + m.time * 1.6));
      }
      final w = u * (.034 + .036 * top);
      final ring = _ring(c, 0);
      canvas
        ..drawPath(
            ring.shift(Offset(0, w * .9)),
            _pen
              ..strokeWidth = w * 1.25
              ..color = Color(look.dark ? 0x59000000 : 0x24400A80))
        ..drawPath(
            ring,
            _pen
              ..strokeWidth = w * 2.4
              ..color = look.glow.withValues(alpha: look.glow.a * (.35 + .65 * top)))
        // The tube: light through its upper half, denser below.
        ..drawPath(
            ring,
            _pen
              ..strokeWidth = w
              ..color = const Color(0xFFFFFFFF) // a shader takes its alpha from here
              ..shader = ui.Gradient.linear(Offset(c.dx, c.dy - base), Offset(c.dx, c.dy + base), [
                const Color(0xFFCDAAF9).withValues(alpha: look.dark ? .62 : .8),
                const Color(0xFF8E4FE0).withValues(alpha: .55 + .4 * top),
                const Color(0xFF4C1391).withValues(alpha: .55 + .4 * top),
              ], const [0, .5, 1]))
        // Its core glows with the band.
        ..drawPath(
            ring,
            _pen
              ..shader = null
              ..strokeWidth = w * .34
              ..color = const Color(0xFFE3CCFF).withValues(alpha: .12 + .6 * top));
      // Light on the upper edge.
      canvas.drawPath(
          _ring(c, w * .3),
          _pen
            ..strokeWidth = math.max(1.2, w * .2)
            ..color = const Color(0xFFFFFFFF)
            ..shader = ui.Gradient.linear(Offset(c.dx, c.dy - base * 1.1), Offset(c.dx, c.dy + base * .5),
                [const Color(0xF2FFFFFF), const Color(0x00FFFFFF)]));
      _pen.shader = null;
    }
    final d = u * (.16 + .07 * m.bass + .03 * m.beat);
    final drop = Rect.fromCircle(center: c, radius: d);
    canvas
      ..drawCircle(c + Offset(0, d * .22), d * 1.08, Paint()..color = Color(look.dark ? 0x66000000 : 0x2B400A80))
      ..drawCircle(c, d * 1.35, Paint()..color = look.glow.withValues(alpha: look.glow.a * (.4 + .6 * m.beat)))
      ..drawCircle(
          c,
          d,
          Paint()
            ..shader = const RadialGradient(center: Alignment(0, .55), radius: .95, colors: [
              Color(0xFFD6B4FF), Color(0xFF8E4FE0), Color(0xFF4C1391), //
            ], stops: [0, .5, 1]).createShader(drop))
      ..drawOval(
          Rect.fromCenter(center: c - Offset(0, d * .5), width: d * 1.2, height: d * .7),
          Paint()
            ..shader = ui.Gradient.linear(c - Offset(0, d * .85), c - Offset(0, d * .15),
                [const Color(0xD9FFFFFF), const Color(0x00FFFFFF)]));
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.model != model || old.look != look;
}

/// Cenas over the whole window while open. Esc closes, the arrows or 1 to 3
/// change the scene; of the other keys only play and record pass: nothing in
/// the project is edited unseen.
class ScenesLayer extends ConsumerWidget {
  const ScenesLayer({super.key, this.onClosed});

  /// Takes the keyboard when what had it is gone.
  final VoidCallback? onClosed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(scenesProvider.select((s) => s != null))
        ? Positioned.fill(child: _Scenes(onClosed))
        : const SizedBox.shrink();
  }
}

class _Scenes extends ConsumerStatefulWidget {
  const _Scenes(this.onClosed);

  final VoidCallback? onClosed;

  @override
  ConsumerState<_Scenes> createState() => _ScenesState();
}

class _ScenesState extends ConsumerState<_Scenes> {
  final _model = SceneModel();
  final _focus = FocusNode(debugLabel: 'scenes');
  /// What had the keyboard: keys act on it again afterwards, and not on the
  /// Playlist.
  FocusNode? _before;
  Timer? _hide;
  bool _bar = true;

  Scenes get _scenes => ref.read(scenesProvider.notifier);

  @override
  void initState() {
    super.initState();
    _showBar();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _before = FocusManager.instance.primaryFocus;
      _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _hide?.cancel();
    _focus.dispose();
    _model.dispose();
    super.dispose();
  }

  /// The bar goes away while the mouse rests.
  void _showBar() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () => setState(() => _bar = false));
    if (!_bar) setState(() => _bar = true);
  }

  static final _pass = {LogicalKeyboardKey.space, LogicalKeyboardKey.keyR};

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    final kb = HardwareKeyboard.instance;
    if (_pass.contains(k) && !kb.isControlPressed && !kb.isAltPressed) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.space) return KeyEventResult.ignored; // Ctrl+Space: pause
    if (shortcutOf('typing').accepts(e, kb)) return KeyEventResult.ignored; // letters and digits may be notes here
    if (k == LogicalKeyboardKey.f4 && kb.isAltPressed) return KeyEventResult.ignored; // Windows closes the window
    if (e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.escape || shortcutOf('scenes').accepts(e, kb)) _scenes.close();
      if (k == LogicalKeyboardKey.arrowRight) _scenes.step(1);
      if (k == LogicalKeyboardKey.arrowLeft) _scenes.step(-1);
      for (final (i, d) in const [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3].indexed) {
        if (k == d) _scenes.show(i);
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    // At once: a question that closes them takes the keyboard after this.
    ref.listen(scenesProvider, (_, s) {
      if (s != null) return;
      final before = _before;
      before?.context?.mounted ?? false ? before!.requestFocus() : widget.onClosed?.call();
    });
    final scene = ref.watch(scenesProvider) ?? 0;
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: MouseRegion(
        cursor: _bar ? MouseCursor.defer : SystemMouseCursors.none,
        onHover: (_) => _showBar(),
        child: GestureDetector(
          key: const Key('scenes'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            _focus.requestFocus();
            _showBar();
          },
          onSecondaryTap: () {},
          child: VisualView(
            model: _model,
            window: null,
            overAll: true,
            child: Stack(fit: StackFit.expand, children: [
              SceneView(scene: scene, model: _model),
              const _Notices(),
              if (_bar)
                Align(
                  alignment: const Alignment(0, .94),
                  child: FittedBox(fit: BoxFit.scaleDown, child: _Glass(
                    radius: 18,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        for (final (i, name) in kSceneNames.indexed)
                          _Choice(key: Key('scene$i'), text: name, on: i == scene, onTap: () => _scenes.show(i)),
                        const SizedBox(width: 10),
                        _Choice(key: const Key('scenesClose'), text: 'Fechar  Esc', on: false, onTap: _scenes.close),
                      ]),
                    ),
                  )),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// [child] on a piece of glass. The glow of the glass is painted over what it
/// holds, so what has to be read lies on top.
class _Glass extends StatelessWidget {
  const _Glass({required this.radius, required this.child});
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fill(child: GlassPanel(radius: BorderRadius.circular(radius), child: const SizedBox.expand())),
        child,
      ]);
}

const _glassShadow = [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)];

/// What the shell below would show: its messages, a lost audio device, and
/// whether R was pressed or a take runs.
class _Notices extends ConsumerWidget {
  const _Notices();

  static const _style = TextStyle(color: Colors.white, fontSize: 12, shadows: _glassShadow);

  Widget _pill(Key key, Widget child) => Padding(
        key: key,
        padding: const EdgeInsets.only(bottom: 8),
        child: _Glass(
          radius: 16,
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7), child: child),
        ),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hint = ref.watch(hintProvider);
    final audioOk = ref.watch(projectProvider.select((s) => s.audioOk));
    final (armed, taking) = ref.watch(recordingProvider.select((r) => (r.record, r.recording)));
    final audio = audioOk
        ? null
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => ref.read(projectProvider.notifier).retryAudio(),
              child: _pill(
                const Key('sceneAudio'),
                const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.volume_off_rounded, size: 16, color: Colors.white),
                  SizedBox(width: 8),
                  Flexible(child: Text('Áudio indisponível — clique para tentar novamente', style: _style)),
                ]),
              ),
            ),
          );
    final message = hint == null || hint.isEmpty ? null : _pill(const Key('sceneHint'), Text(hint, style: _style));
    final record = !armed && !taking
        ? null
        : _pill(
            const Key('sceneRecord'),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: taking ? const Color(0xFFFF3B2F) : null,
                  border: Border.all(color: const Color(0xFFFF3B2F), width: 2.5),
                  boxShadow: taking ? const [BoxShadow(color: Color(0xCCFF3B2F), blurRadius: 8)] : null,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(child: Text(taking ? 'Gravando' : 'Gravação ligada', style: _style)),
            ]),
          );
    return Padding(
      padding: const EdgeInsets.all(18),
      child: LayoutBuilder(
        builder: (_, c) => c.maxWidth < 900
            // Narrow: one below the other.
            ? Align(
                alignment: Alignment.topCenter,
                child: Column(mainAxisSize: MainAxisSize.min, children: [?record, ?audio, ?message]),
              )
            // The same room on both sides: the messages stay in the middle.
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Align(alignment: Alignment.topLeft, child: record)),
                Expanded(
                  flex: 2,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [?audio, ?message]),
                ),
                const Expanded(child: SizedBox()),
              ]),
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({super.key, required this.text, required this.on, required this.onTap});
  final String text;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
                // The one on is lit; the others are the glass itself.
                gradient: on
                    ? const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFFFFFFFF), Color(0xFFEADCFF)])
                    : null,
                boxShadow: on ? const [BoxShadow(color: Color(0x80FFFFFF), blurRadius: 8)] : null,
                borderRadius: BorderRadius.circular(12)),
            child: Text(text,
                style: TextStyle(
                    color: on ? const Color(0xFF4C1391) : Colors.white,
                    fontSize: 12,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                    shadows: on ? null : _glassShadow)),
          ),
        ),
      );
}
