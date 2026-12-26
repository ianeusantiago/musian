import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/automation.dart';
import '../../state/effects.dart';
import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../automation/automation_menu.dart';
import '../controls/desktop_menu.dart';
import '../controls/knob.dart';
import 'fx_knob.dart';

/// One colour per band (point, faint shape, row); readable on both themes.
const kEqBandColors = [
  Color(0xFFD9485F), Color(0xFFDD7420), Color(0xFFB08A12), Color(0xFF2F9A58), //
  Color(0xFF2391B5), Color(0xFF4A72E0), Color(0xFF9B51E0),
];

const double _point = 16;
const double _viewDb = 24; // the graph shows ±24 dB; band gains reach ±18
const _minSize = Size(740, 280);

double _yOf(double db, double h) => (1 - (db + _viewDb) / (2 * _viewDb)) * h;
double _dbOf(double y, double h) => (1 - y / h) * 2 * _viewDb - _viewDb;

/// Body of the Parametric EQ window: response graph with one draggable point
/// per band (x = frequency, y = gain, wheel = Q) above a compact row per band.
class ParamEqView extends ConsumerWidget {
  const ParamEqView({super.key, required this.insert, required this.slot, required this.mix});
  final int insert, slot;

  /// The slot's Mix control (shared with the other effect windows).
  final Widget mix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final s = ref.watch(mixerProvider.select((m) => m[insert].slots[slot]));
    return LayoutBuilder(builder: (context, c) {
      // A window smaller than this shows the top left part.
      final size = Size(math.max(c.maxWidth, _minSize.width), math.max(c.maxHeight, _minSize.height));
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: size.width,
          maxWidth: size.width,
          minHeight: size.height,
          maxHeight: size.height,
          child: Column(
            key: const Key('paramEqView'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _Graph(insert: insert, slot: slot),
              ),
              const SizedBox(height: 10),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (var b = 0; b < kEqBandCount; b++)
                  Expanded(child: _BandColumn(insert: insert, slot: slot, band: b, fx: s)),
                SizedBox(
                  width: 56,
                  child: Column(children: [
                    FxParamKnob(insert: insert, slot: slot, param: kEqOutput, size: 26),
                    const SizedBox(height: 4),
                    Text('SAÍDA',
                        style: TextStyle(
                            fontSize: 8, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
                    const SizedBox(height: 2),
                    Text(s.spec!.params[kEqOutput].format(s.params[kEqOutput]),
                        key: const Key('fxParamValue$kEqOutput'),
                        style: musianMono.copyWith(fontSize: 10, color: p.textMuted)),
                  ]),
                ),
                mix,
              ]),
            ],
          ),
        ),
      );
    });
  }
}

/// Band type menu; [ref] is read when an item is chosen.
List<Widget> _typeItems(WidgetRef ref, int i, int k, int band, int current) => [
      MenuCaption('Banda ${band + 1}'),
      for (var t = 0; t < kEqTypes.length; t++)
        MenuItemButton(
          key: Key('eqType$band-$t'),
          leadingIcon: MenuMark.radio(current == t),
          onPressed: () => ref.read(mixerProvider.notifier).nudgeFxParam(i, k, band * 4, eqTypeNorm(t)),
          child: Text(kEqTypes[t]),
        ),
    ];

class _Graph extends ConsumerWidget {
  const _Graph({required this.insert, required this.slot});
  final int insert, slot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final rate = ref.watch(projectProvider.select((s) => s.sampleRate)).toDouble();
    var shown = ref.watch(mixerProvider.select((m) => m[insert].slots[slot].params));
    // While SONG plays, automated parameters show the engine's live value.
    final targets = [
      for (final a in ref.watch(automationsProvider))
        if (a.target.kind == kAutoFxParam && a.target.a == insert && a.target.b == slot) a.target,
    ];
    if (targets.isNotEmpty && ref.watch(projectProvider.select((s) => s.isPlaying && s.songMode))) {
      ref.watch(projectProvider.select((s) => s.positionFrames));
      shown = [...shown];
      for (final t in targets) {
        final v = ref.read(engineProvider).automationValue(t.kind, t.a, t.b, t.c);
        if (v >= 0 && t.c < shown.length) shown[t.c] = v;
      }
    }
    return LayoutBuilder(builder: (context, c) {
      // The Stack is half a point wider on each side, so that a point at 20 Hz
      // or 20 kHz can be grabbed anywhere.
      final size = Size(c.maxWidth - _point, c.maxHeight);
      return Stack(children: [
        Positioned.fill(
          left: _point / 2,
          right: _point / 2,
          child: RepaintBoundary(
            child: CustomPaint(key: const Key('paramEqGraph'), painter: _EqPainter(shown, rate, p)),
          ),
        ),
        for (var b = 0; b < kEqBandCount; b++)
          Positioned(
            // The knob's log scale is the graph's axis: 20 Hz..20 kHz.
            left: shown[b * 4 + 1] * size.width,
            top: _pointY(shown, b, size.height) - _point / 2,
            child: _BandPoint(insert: insert, slot: slot, band: b, graph: size, shown: shown),
          ),
      ]);
    });
  }
}

double _pointY(List<double> v, int band, double h) =>
    _yOf(eqTypeHasGain(eqTypeOf(v[band * 4])) ? eqGainOf(v[band * 4 + 2]) : 0, h);

/// Numbered point of one band.
class _BandPoint extends ConsumerStatefulWidget {
  const _BandPoint(
      {required this.insert, required this.slot, required this.band, required this.graph, required this.shown});
  final int insert, slot, band;
  final Size graph;

  /// Parameters the graph shows (live while an automation plays): where a drag starts.
  final List<double> shown;

  @override
  ConsumerState<_BandPoint> createState() => _BandPointState();
}

class _BandPointState extends ConsumerState<_BandPoint> {
  final _menu = MenuController();
  FxDrag? _drag; // while the mouse button is down
  Offset _pos = Offset.zero;
  bool _join = false; // the next wheel notch extends the last one

  int get _p => widget.band * 4;
  Mixer get _mx => ref.read(mixerProvider.notifier);
  List<double> get _params => ref.read(mixerProvider)[widget.insert].slots[widget.slot].params;

  @override
  void didUpdateWidget(_BandPoint old) {
    super.didUpdateWidget(old);
    if (old.insert != widget.insert || old.slot != widget.slot) {
      _drag?.endLater(); // kept until the release, so later moves do nothing
      _join = false;
    }
  }

  @override
  void dispose() {
    _drag?.endLater();
    _drag = null;
    super.dispose();
  }

  void _hint() {
    final v = _params, type = eqTypeOf(v[_p]);
    ref.read(hintProvider.notifier).show([
      'Banda ${widget.band + 1}: ${kEqTypes[type]}',
      formatHz(eqFreqOf(v[_p + 1])),
      if (eqTypeHasGain(type)) formatDb(eqGainOf(v[_p + 2])),
      'Q ${eqEffectiveQ(type, v[_p + 3]).toStringAsFixed(2)}',
      if (_drag == null) 'Roda: Q  |  Botão direito: tipo  |  Duplo clique: padrão',
    ].join('  |  '));
  }

  void _down(PointerDownEvent e) {
    _join = false;
    if (e.buttons != kPrimaryButton) return;
    _drag = _mx.beginFxDrag(widget.insert, widget.slot);
    _pos = Offset(widget.shown[_p + 1] * widget.graph.width,
        _pointY(widget.shown, widget.band, widget.graph.height));
  }

  void _move(PointerMoveEvent e) {
    final drag = _drag;
    if (drag == null || !drag.active) return;
    final d = e.localDelta * (HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1);
    _pos += d;
    if (d.dx != 0) drag.set(_p + 1, _pos.dx / widget.graph.width);
    if (d.dy != 0 && eqTypeHasGain(eqTypeOf(_params[_p]))) {
      drag.set(_p + 2, eqGainNorm(_dbOf(_pos.dy, widget.graph.height)));
    }
    _hint();
  }

  void _up() {
    _drag?.end();
    _drag = null;
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0 || _drag != null) return;
    final step = (e.scrollDelta.dy < 0 ? 0.02 : -0.02) * (HardwareKeyboard.instance.isShiftPressed ? 0.1 : 1);
    _mx.nudgeFxParam(widget.insert, widget.slot, _p + 3, _params[_p + 3] + step, join: _join);
    _join = true;
    _hint();
  }

  /// Double-click: the band's default type, frequency, gain and Q.
  void _reset() {
    final defaults = fxType(7)!.defaults;
    final all = _mx.beginFxDrag(widget.insert, widget.slot);
    for (var n = _p; n < _p + 4; n++) {
      all.set(n, defaults[n]);
    }
    all.end();
    _hint();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final type = ref.watch(mixerProvider.select((m) {
      final v = m[widget.insert].slots[widget.slot].params;
      return _p < v.length ? eqTypeOf(v[_p]) : 0;
    }));
    return MenuAnchor(
      controller: _menu,
      menuChildren: _typeItems(ref, widget.insert, widget.slot, widget.band, type),
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        onEnter: (_) => _hint(),
        onExit: (_) {
          _join = false;
          ref.read(hintProvider.notifier).clear();
        },
        child: Listener(
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: (_) => _up(),
          onPointerCancel: (_) => _up(),
          onPointerSignal: _wheel,
          child: GestureDetector(
            key: Key('eqPoint${widget.band}'),
            behavior: HitTestBehavior.opaque,
            onDoubleTap: _reset,
            onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
            child: _Badge(band: widget.band, size: _point, off: type == 0, p: p),
          ),
        ),
      ),
    );
  }
}

/// Numbered disc of a band; hollow when the band is off.
class _Badge extends StatelessWidget {
  const _Badge({required this.band, required this.size, required this.off, required this.p});
  final int band;
  final double size;
  final bool off;
  final MusianPalette p;

  @override
  Widget build(BuildContext context) {
    final color = kEqBandColors[band];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: off ? p.content : color,
        border: Border.all(color: off ? color.withValues(alpha: .6) : p.content, width: 1.5),
      ),
      child: Text('${band + 1}',
          style: TextStyle(
              fontSize: size * .56,
              height: 1,
              fontWeight: FontWeight.w700,
              color: off ? p.textMuted : Colors.white)),
    );
  }
}

/// Type button and Freq / Gain / Q knobs of one band.
class _BandColumn extends ConsumerStatefulWidget {
  const _BandColumn({required this.insert, required this.slot, required this.band, required this.fx});
  final int insert, slot, band;
  final FxSlot fx;

  @override
  ConsumerState<_BandColumn> createState() => _BandColumnState();
}

class _BandColumnState extends ConsumerState<_BandColumn> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final (i, k, b) = (widget.insert, widget.slot, widget.band);
    final n0 = b * 4;
    final specs = widget.fx.spec!.params, v = widget.fx.params;
    final type = eqTypeOf(v[n0]), off = type == 0;

    Widget row(int n, String label, String value, {required bool used}) => Opacity(
          opacity: used ? 1 : .4,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Row(children: [
              FxParamKnob(insert: i, slot: k, param: n, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 7, height: 1.2, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: p.text)),
                  Text(value,
                      key: Key('fxParamValue$n'),
                      maxLines: 1,
                      softWrap: false,
                      style: musianMono.copyWith(fontSize: 9, height: 1.2, color: p.textMuted)),
                ]),
              ),
            ]),
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AutomationMenu(
          target: AutoTarget(kAutoFxParam, i, k, n0),
          name: automationName(specs[n0].fullName, widget.fx.displayName),
          norm: v[n0],
          builder: (context, automated, live) => MenuAnchor(
            controller: _menu,
            menuChildren: _typeItems(ref, i, k, b, type),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => ref
                  .read(hintProvider.notifier)
                  .tip('Banda ${b + 1}: ${kEqTypes[type]}  |  Clique: tipo  |  Botão direito: automação'),
              onExit: (_) => ref.read(hintProvider.notifier).clear(),
              child: GestureDetector(
                key: Key('eqTypeButton$b'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _menu.isOpen ? _menu.close() : _menu.open(),
                child: Container(
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: p.contentAlt,
                    border: Border.all(color: p.gridLine),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Row(children: [
                    _Badge(band: b, size: 13, off: off, p: p),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(specs[n0].format(live ?? v[n0]),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: off ? p.textMuted : p.text)),
                    ),
                    if (automated) const AutomatedMark(size: 5),
                  ]),
                ),
              ),
            ),
          ),
        ),
        row(n0 + 1, 'FREQ.', specs[n0 + 1].format(v[n0 + 1]), used: !off),
        row(n0 + 2, 'GANHO', specs[n0 + 2].format(v[n0 + 2]), used: eqTypeHasGain(type)),
        // Shelves stop at Q 2: show the Q that is heard.
        row(n0 + 3, 'Q', eqEffectiveQ(type, v[n0 + 3]).toStringAsFixed(2), used: !off),
      ]),
    );
  }
}

class _EqPainter extends CustomPainter {
  _EqPainter(this.params, this.rate, this.p);
  final List<double> params;
  final double rate;
  final MusianPalette p;

  static const _lines = [
    30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, //
    1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000,
  ];
  static const _labels = {
    50: '50', 100: '100', 200: '200', 500: '500', 1000: '1k', 2000: '2k', 5000: '5k', 10000: '10k', //
  };

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final frame = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4));
    canvas.save();
    canvas.clipRRect(frame);
    canvas.drawRect(Offset.zero & size, Paint()..color = p.content);

    Paint line(double alpha) => Paint()..color = p.textMuted.withValues(alpha: alpha);
    final faint = line(.10), strong = line(.24), zero = line(.55);
    double xOf(int hz) => math.log(hz / 20) / math.log(1000) * w;
    void text(String s, Offset at) {
      final t = TextPainter(
        text: TextSpan(text: s, style: musianMono.copyWith(fontSize: 8, color: p.textMuted)),
        textDirection: TextDirection.ltr,
      )..layout();
      t.paint(canvas, at);
      t.dispose();
    }

    for (final f in _lines) {
      final x = xOf(f), label = _labels[f];
      canvas.drawLine(Offset(x, 0), Offset(x, h), label == null ? faint : strong);
      if (label != null) text(label, Offset(x + 3, h - 12));
    }
    for (var db = -18; db <= 18; db += 6) {
      final y = _yOf(db.toDouble(), h);
      canvas.drawLine(Offset(0, y), Offset(w, y), db == 0 ? zero : strong);
      text(db > 0 ? '+$db' : '$db', Offset(4, y - 11));
    }

    final r = EqResponse(params, rate);
    final n = math.max(2, w.ceil());
    Path curve(double Function(double hz) f) {
      final path = Path();
      for (var x = 0; x <= n; x++) {
        // Steep slopes only need to leave the graph.
        final y = _yOf(f(eqFreqOf(x / n)).clamp(-_viewDb * 1.5, _viewDb * 1.5), h);
        x == 0 ? path.moveTo(0, y) : path.lineTo(w * x / n, y);
      }
      return path;
    }

    for (var b = 0; b < kEqBandCount; b++) {
      if (!r.active(b)) continue;
      final shape = curve((hz) => r.bandDb(b, hz)), color = kEqBandColors[b];
      canvas.drawPath(
          shape,
          Paint()
            ..color = color.withValues(alpha: .45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
      shape
        ..lineTo(w, _yOf(0, h))
        ..lineTo(0, _yOf(0, h))
        ..close();
      canvas.drawPath(shape, Paint()..color = color.withValues(alpha: .13));
    }
    canvas.drawPath(
        curve(r.totalDb),
        Paint()
          ..color = p.accent
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 2);
    canvas.restore();
    canvas.drawRRect(frame.deflate(.5), line(.3)..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(_EqPainter old) => old.params != params || old.rate != rate || old.p != p;
}
