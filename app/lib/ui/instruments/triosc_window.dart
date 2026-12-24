import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/channel_rack.dart';
import '../../state/instruments.dart';
import '../../theme/musian_theme.dart';
import '../controls/knob.dart';
import 'instrument_controls.dart';

/// Tri Osc: one row per oscillator (wave pictures, then its knobs) and the
/// settings all three share.
class TriOscView extends ConsumerWidget {
  const TriOscView(this.channel, {super.key});
  final ChannelModel channel;

  Widget _row(MusianPalette p, WidgetRef ref, int o) {
    final base = o * TriP.count, wave = base + TriP.wave;
    final spec = channel.instrument!.params[wave];
    final now = spec.choiceIndex(channel.instrumentParams[wave]);
    Widget knob(int n, [KnobColor color = KnobColor.purple]) =>
        InstrumentKnob(channel.id, base + n, color: color, size: 26, width: 56);
    return InstrumentPanel(
      title: 'Oscilador ${o + 1}',
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 132,
          child: Wrap(spacing: 3, runSpacing: 3, children: [
            for (var k = 0; k < kTriOscWaves.length; k++)
              HintArea(
                'Clique: onda ${kTriOscWaves[k].toLowerCase()}',
                child: GestureDetector(
                  key: Key('instChoice${wave}_$k'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => ref
                      .read(channelRackProvider.notifier)
                      .setInstrumentParam(channel.id, wave, spec.choiceValue(k)),
                  child: CustomPaint(size: const Size(41, 26), painter: WavePicture(k, k == now, p)),
                ),
              ),
          ]),
        ),
        const SizedBox(width: 6),
        knob(TriP.volume, KnobColor.yellow),
        knob(TriP.pan),
        knob(TriP.coarse),
        knob(TriP.fine),
        knob(TriP.phase),
        knob(TriP.detune),
        knob(TriP.stereoPhase),
        InstrumentSwitch(channel, base + TriP.invert, width: 56, hint: 'Clique: inverter a onda'),
      ]),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: 610,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var o = 0; o < 3; o++) ...[_row(p, ref, o), const SizedBox(height: 6)],
            InstrumentPanel(
              child: Row(children: [
                InstrumentKnob(channel.id, TriP.phaseRandom, size: 26, width: 80),
                InstrumentSwitch(channel, TriP.modulate,
                    width: 90, hint: 'Clique: o oscilador 3 deixa de soar e modula os outros dois'),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Button face with two turns of wave [wave].
class WavePicture extends CustomPainter {
  WavePicture(this.wave, this.on, this.p);
  final int wave;
  final bool on;
  final MusianPalette p;

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(3));
    canvas.drawRRect(box, Paint()..color = on ? p.accent : p.contentAlt);
    canvas.drawRRect(box.deflate(.5), Paint()
      ..color = p.gridLine
      ..style = PaintingStyle.stroke);
    final path = Path();
    final w = size.width - 8, h = size.height / 2;
    for (var i = 0; i <= 72; i++) {
      final y = h - triOscWaveAt(wave, i / 36) * (h - 5);
      i == 0 ? path.moveTo(4, y) : path.lineTo(4 + w * i / 72, y);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = on ? Colors.white : p.text
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3);
  }

  @override
  bool shouldRepaint(WavePicture old) => old.on != on || old.p != p || old.wave != wave;
}
