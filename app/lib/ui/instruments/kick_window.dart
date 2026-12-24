import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/instruments.dart';
import '../../state/synth.dart' show formatSeconds;
import '../../theme/musian_theme.dart';
import '../controls/knob.dart';
import 'instrument_controls.dart';

/// Kick: its pitch and volume over time above the knobs.
class KickView extends StatelessWidget {
  const KickView(this.channel, {super.key});
  final ChannelModel channel;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    Widget knob(int n, [KnobColor color = KnobColor.purple]) =>
        InstrumentKnob(channel.id, n, color: color, width: 58);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        HintArea(
          'Roxo: pitch  |  Amarelo: volume',
          click: false,
          child: SizedBox(
            height: 120,
            child: CustomPaint(
              key: const Key('kickCurve'),
              painter: KickCurvePainter(channel.instrumentParams, p),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          InstrumentPanel(
            title: 'Pitch',
            child: Row(mainAxisSize: MainAxisSize.min,
                children: [knob(KickP.maxHz), knob(KickP.minHz), knob(KickP.pitchDecay)]),
          ),
          InstrumentPanel(
            title: 'Volume',
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              knob(KickP.hold),
              knob(KickP.volDecay),
              knob(KickP.velocity),
              knob(KickP.output, KnobColor.yellow),
            ]),
          ),
          InstrumentPanel(
            title: 'Ataque e cor',
            child: Row(mainAxisSize: MainAxisSize.min,
                children: [knob(KickP.click), knob(KickP.clickTone), knob(KickP.drive)]),
          ),
          InstrumentPanel(
            title: 'Teclado',
            child: InstrumentSwitch(channel, KickP.keyTrack,
                hint: 'Clique: o pitch segue as notas do Piano Roll (C5 = sem mudança)'),
          ),
        ]),
      ]),
    );
  }
}

/// Pitch (purple, log scale) and volume (yellow) of a hit.
class KickCurvePainter extends CustomPainter {
  KickCurvePainter(this.params, this.p);
  final List<double> params;
  final MusianPalette p;

  /// Seconds shown: until the volume is nearly gone.
  static double span(List<double> k) =>
      math.max(.08, kickHold(k[KickP.hold]) + .75 * kickVolDecay(k[KickP.volDecay]));

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(5));
    canvas.drawRRect(
        box,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color.lerp(p.content, Colors.white, .15)!, p.content],
          ).createShader(Offset.zero & size));
    canvas.save();
    canvas.clipRRect(box);
    final total = span(params);
    final grid = Paint()..color = p.gridLine;
    for (var i = 1; i < 8; i++) {
      canvas.drawLine(Offset(size.width * i / 8, 0), Offset(size.width * i / 8, size.height), grid);
    }
    const pad = 6.0;
    final h = size.height - 2 * pad;
    // 20 Hz .. 4 kHz, the range of the two frequency knobs.
    double pitchY(double hz) => pad + h * (1 - (math.log(hz / 20) / math.log(200)).clamp(0.0, 1.0));
    double volY(double v) => pad + h * (1 - v);
    final pitch = Path(), vol = Path();
    for (var x = 0.0; x <= size.width; x += 1) {
      final t = x / size.width * total;
      final a = pitchY(kickHzAt(params, t)), b = volY(kickLevelAt(params, t));
      x == 0 ? pitch.moveTo(x, a) : pitch.lineTo(x, a);
      x == 0 ? vol.moveTo(x, b) : vol.lineTo(x, b);
    }
    final fill = Path.from(vol)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = kInstrumentVolColor.withValues(alpha: .15));
    Paint line(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawPath(vol, line(kInstrumentVolColor));
    canvas.drawPath(pitch, line(readableAccent(p)));
    final tp = TextPainter(
      text: TextSpan(text: formatSeconds(total), style: TextStyle(fontSize: 9, color: p.textMuted)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width - tp.width - 5, size.height - tp.height - 2));
    canvas.restore();
    canvas.drawRRect(box.deflate(.5), Paint()
      ..color = p.gridLine
      ..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(KickCurvePainter old) => old.params != params || old.p != p;
}
