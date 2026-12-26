import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import 'insert_strip.dart';
import 'live_control.dart';

const double _handle = 12;

double _xOf(double f, double w) =>
    math.log(f / kEqMinFreq) / math.log(kEqMaxFreq / kEqMinFreq) * w;

double _fOf(double x, double w) =>
    kEqMinFreq * math.pow(kEqMaxFreq / kEqMinFreq, (x / w).clamp(0.0, 1.0)).toDouble();

double _yOf(double g, double h) => (1 - (g + kEqMaxGain) / (2 * kEqMaxGain)) * h;

double _gOf(double y, double h) =>
    ((1 - (y / h).clamp(0.0, 1.0)) * 2 - 1) * kEqMaxGain;

/// Right dock of the Mixer: EQ curve of the selected insert (drag a band
/// handle: x = frequency, y = gain) plus one gain slider per band.
class EqPanel extends ConsumerStatefulWidget {
  const EqPanel({super.key});

  @override
  ConsumerState<EqPanel> createState() => _EqPanelState();
}

class _EqPanelState extends ConsumerState<EqPanel> {
  int? _band;
  LiveDrag<EqBand>? _drag;
  Offset _pos = Offset.zero;

  // Width drag (right button): Q at the press, how far it went.
  double? _q0;
  double _dy = 0;
  bool _join = false;
  final _widthMenu = [for (var b = 0; b < 3; b++) MenuController()];

  @override
  void dispose() {
    _drag?.endLater();
    super.dispose();
  }

  static double _qOf(EqBand e, int b) => e.q ?? kEqDefaultQ[b];
  static String _qText(double q) => 'Largura: Q ${q.toStringAsFixed(2)}';

  void _setQ(int insert, int b, double? q, {bool join = false}) {
    final e = ref.read(mixerProvider)[insert].eq[b];
    final x = q?.clamp(kEqMinQ, kEqMaxQ);
    _mixer.nudge(_mixer.eqParam(insert, b), EqBand(e.freq, e.gain, x), join: join);
    _hint(_qText(x ?? kEqDefaultQ[b]));
  }

  void _down(PointerDownEvent e, int sel, int b, EqBand now, double w, double h) {
    if (e.buttons != kPrimaryButton && e.buttons != kSecondaryButton) return;
    _band = b;
    _join = false;
    _pos = Offset(_xOf(now.freq, w), _yOf(now.gain, h));
    _q0 = e.buttons == kSecondaryButton ? _qOf(now, b) : null;
    _dy = 0;
    _drag = _mixer.beginDrag(_mixer.eqParam(sel, b));
  }

  void _move(PointerMoveEvent e, int b, double w, double h) {
    final drag = _drag, q0 = _q0;
    if (!mounted || _band != b || drag == null) return;
    final now = drag.param.read()!;
    if (q0 == null) {
      _pos += e.localDelta;
      return drag.set(EqBand(_fOf(_pos.dx, w), _gOf(_pos.dy, h), now.q));
    }
    _dy += e.localDelta.dy;
    if (_dy.abs() < 3) return; // a click opens the menu
    // Up = narrower; 40 px double or halve the Q.
    final q = (q0 * math.pow(2, -_dy / 40)).clamp(kEqMinQ, kEqMaxQ).toDouble();
    drag.set(EqBand(now.freq, now.gain, q));
    _hint(_qText(q));
  }

  void _up(int b, {bool cancel = false}) {
    if (_band != b) return;
    _band = null;
    _drag?.end();
    _drag = null;
    if (mounted && !cancel && _q0 != null && _dy.abs() < 3) _widthMenu[b].open();
  }

  void _wheel(PointerSignalEvent e, int sel, int b) {
    if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
    _setQ(sel, b, _qOf(ref.read(mixerProvider)[sel].eq[b], b) * (e.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1), join: _join);
    _join = true;
  }

  Mixer get _mixer => ref.read(mixerProvider.notifier);

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
  void _tip(String s) => ref.read(hintProvider.notifier).tip(s);
  void _unhint() => ref.read(hintProvider.notifier).clear();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final sel = ref.watch(selectedInsertProvider);
    final m = ref.watch(mixerProvider)[sel];
    final rate = ref.watch(projectProvider.select((s) => s.sampleRate)).toDouble();
    const labels = ['Grave', 'Médio', 'Agudo'];

    final graph = LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: CustomPaint(key: const Key('eqGraph'), painter: _EqPainter(m.eq, rate, p)),
          ),
          for (var b = 0; b < 3; b++)
            Positioned(
              left: _xOf(m.eq[b].freq, w) - _handle / 2,
              top: _yOf(m.eq[b].gain, h) - _handle / 2,
              child: MouseRegion(
                cursor: SystemMouseCursors.move,
                onEnter: (_) => _tip('Arraste: frequência e ganho  |  Arraste com o botão direito ou roda: largura'),
                onExit: (_) {
                  _join = false;
                  _unhint();
                },
                child: MenuAnchor(
                  controller: _widthMenu[b],
                  menuChildren: [
                    const MenuCaption('Largura'),
                    for (final (name, q) in const [
                      ('Padrão', null), ('Muito larga', 0.3), ('Larga', 0.5), ('Média', 1.5), //
                      ('Estreita', 4.0), ('Muito estreita', 8.0),
                    ])
                      MenuItemButton(
                        leadingIcon: MenuMark.radio(m.eq[b].q == q),
                        onPressed: () => _setQ(sel, b, q),
                        child: Text(q == null ? name : '$name (Q ${q.toStringAsFixed(1)})'),
                      ),
                  ],
                  child: Listener(
                  key: Key('eqHandle$b'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) => _down(e, sel, b, m.eq[b], w, h),
                  onPointerMove: (e) => _move(e, b, w, h),
                  onPointerUp: (_) => _up(b),
                  onPointerCancel: (_) => _up(b, cancel: true),
                  onPointerSignal: (e) => _wheel(e, sel, b),
                  child: Container(
                    width: _handle,
                    height: _handle,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: p.content,
                      border: Border.all(color: p.accent, width: 2),
                    ),
                    child: Text('${b + 1}', style: TextStyle(fontSize: 7, color: p.text)),
                  ),
                ),
                ),
              ),
            ),
        ],
      );
    });

    return Container(
      color: p.panel,
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('EQ – ${m.name}', style: TextStyle(fontSize: 11, color: p.text)),
          const SizedBox(height: 6),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(_handle / 2),
                    child: graph,
                  ),
                ),
                const SizedBox(width: 8),
                for (var b = 0; b < 3; b++)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Column(
                      children: [
                        Expanded(
                          child: MouseRegion(
                            onEnter: (_) => _tip('Arraste: ganho de ${labels[b].toLowerCase()}'),
                            onExit: (_) => _unhint(),
                            child: LiveControl<EqBand>(
                              param: _mixer.eqParam(sel, b),
                              builder: (_, change) => Fader(
                                key: Key('eqGain$b'),
                                value: m.eq[b].gain,
                                min: -kEqMaxGain,
                                max: kEqMaxGain,
                                width: 14,
                                onChanged: (g) => change(EqBand(m.eq[b].freq, g, m.eq[b].q)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(labels[b], style: TextStyle(fontSize: 9, color: p.textMuted)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EqPainter extends CustomPainter {
  _EqPainter(this.bands, this.rate, this.p);
  final List<EqBand> bands;
  final double rate;
  final MusianPalette p;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = p.content);
    final grid = Paint()
      ..color = p.gridLine
      ..strokeWidth = 1;
    for (final f in const [100.0, 1000.0, 10000.0]) {
      final x = _xOf(f, w);
      canvas.drawLine(Offset(x, 0), Offset(x, h), grid);
    }
    for (final g in const [-12.0, 0.0, 12.0]) {
      final y = _yOf(g, h);
      canvas.drawLine(Offset(0, y), Offset(w, y), grid);
    }
    final path = Path();
    const n = 160;
    for (var k = 0; k <= n; k++) {
      final x = w * k / n;
      final db = eqResponseDb(bands, _fOf(x, w), rate).clamp(-kEqMaxGain, kEqMaxGain);
      final y = _yOf(db, h);
      k == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = p.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_EqPainter old) => old.bands != bands || old.rate != rate || old.p != p;
}
