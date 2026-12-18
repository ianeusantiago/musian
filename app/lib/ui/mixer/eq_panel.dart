import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import 'insert_strip.dart';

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
  EqBand? _from;
  Offset _pos = Offset.zero;

  Mixer get _mixer => ref.read(mixerProvider.notifier);

  void _hint(String s) => ref.read(hintProvider.notifier).show(s);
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
                onEnter: (_) => _hint('Arraste: frequência (horizontal) e ganho (vertical)'),
                onExit: (_) => _unhint(),
                child: Listener(
                  key: Key('eqHandle$b'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    if (e.buttons != kPrimaryButton) return;
                    _band = b;
                    _from = m.eq[b];
                    _pos = Offset(_xOf(m.eq[b].freq, w), _yOf(m.eq[b].gain, h));
                  },
                  onPointerMove: (e) {
                    if (_band != b) return;
                    _pos += e.delta;
                    _mixer.applyEq(sel, b, EqBand(_fOf(_pos.dx, w), _gOf(_pos.dy, h)));
                  },
                  onPointerUp: (_) {
                    final from = _from;
                    if (_band != b || from == null) return;
                    _band = null;
                    _from = null;
                    final to = ref.read(mixerProvider)[sel].eq[b];
                    if (to.freq != from.freq || to.gain != from.gain) {
                      _mixer.commitEq(sel, b, from, to);
                    }
                  },
                  onPointerCancel: (_) => _band = null,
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
                            onEnter: (_) => _hint('Arraste: ganho de ${labels[b].toLowerCase()}'),
                            onExit: (_) => _unhint(),
                            child: Fader(
                              key: Key('eqGain$b'),
                              value: m.eq[b].gain,
                              min: -kEqMaxGain,
                              max: kEqMaxGain,
                              width: 14,
                              onChanged: (g) =>
                                  _mixer.applyEq(sel, b, EqBand(m.eq[b].freq, g)),
                              onCommit: (from, to) => _mixer.commitEq(
                                  sel, b, EqBand(m.eq[b].freq, from), EqBand(m.eq[b].freq, to)),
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
