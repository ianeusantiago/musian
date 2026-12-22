import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/mixer_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import 'insert_icons.dart';
import 'meter.dart';

/// Sizes and parts of a strip in each layout.
class StripMetrics {
  const StripMetrics({
    required this.width,
    required this.meter,
    required this.gap,
    required this.fader,
    required this.pan,
    required this.details,
    required this.decibels,
  });

  /// Of the strip's box; it takes 2 px more.
  final double width;
  final double meter, gap, fader, pan;

  /// Separation, delay, phase, swap and input rows.
  final bool details;

  /// Volume in dB under the fader.
  final bool decibels;

  double get extent => width + 2;

  static const compact =
      StripMetrics(width: 38, meter: 8, gap: 3, fader: 14, pan: 18, details: false, decibels: false);
  static const wide =
      StripMetrics(width: 56, meter: 9, gap: 6, fader: 16, pan: 22, details: true, decibels: false);
  static const extra =
      StripMetrics(width: 88, meter: 26, gap: 10, fader: 22, pan: 30, details: true, decibels: true);

  static StripMetrics of(MixerLayout l) => switch (l) {
        MixerLayout.compact => compact,
        MixerLayout.wide => wide,
        MixerLayout.extra => extra,
      };
}

/// "−3.1 dB", "−∞ dB" of a linear volume.
String volumeDb(double v) {
  if (v <= 0) return '−∞ dB';
  final db = (200 * math.log(v) / math.ln10).round() / 10;
  return '${db.toStringAsFixed(1).replaceFirst('-', '−')} dB';
}

/// Meter of insert [insert]: peaks, or the recent waveform (Alt+W). Repaints
/// alone, without rebuilding its strip.
class StripMeter extends ConsumerWidget {
  const StripMeter(this.insert, {super.key});
  final int insert;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final meters = ref.watch(mixerMetersProvider);
    final wave = ref.watch(mixerViewProvider.select((v) => v.wave));
    if (wave) {
      return RepaintBoundary(
        child: CustomPaint(
          painter: WaveMeterPainter(meters, insert, Theme.of(context).extension<MusianPalette>()!),
          size: Size.infinite,
        ),
      );
    }
    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: meters,
        builder: (_, _) {
          final (l, r) = meters.level(insert);
          return MixerMeter(left: l, right: r);
        },
      ),
    );
  }
}

/// "C" (Atual) column after Master: name and meter of the selected insert.
class CurrentStrip extends ConsumerWidget {
  const CurrentStrip({super.key, required this.metrics});
  final StripMetrics metrics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final sel = ref.watch(selectedInsertProvider);
    final look = ref.watch(mixerProvider.select((l) => l[sel].look));
    return MouseRegion(
      onEnter: (_) => ref.read(hintProvider.notifier).show('Atual: espelha o insert selecionado (${look.name})'),
      onExit: (_) => ref.read(hintProvider.notifier).clear(),
      child: Container(
        key: const Key('mixCurrent'),
        width: metrics.width,
        margin: const EdgeInsets.fromLTRB(1, 0, 1, kSendAreaHeight),
        padding: const EdgeInsets.fromLTRB(3, 3, 3, 4),
        decoration: BoxDecoration(
          color: p.panel,
          border: Border.all(color: p.gridLine),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Column(children: [
          SizedBox(height: 18, child: InsertName(look: look, selected: true)),
          const SizedBox(height: 4),
          Text('C', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: p.textMuted)),
          const SizedBox(height: 4),
          Expanded(child: SizedBox(width: metrics.meter * 1.6, child: StripMeter(sel))),
        ]),
      ),
    );
  }
}

/// Height under the strips for the routing arrows.
const double kSendAreaHeight = 42;

/// Name box of a strip: colour bar, icon and name.
class InsertName extends StatelessWidget {
  const InsertName({super.key, required this.look, required this.selected});
  final InsertLook look;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final color = look.colorIndex == null ? null : p.trackStrip[look.colorIndex! % p.trackStrip.length];
    final icon = kInsertIcons[look.icon];
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: selected ? p.gridLine : p.contentAlt,
        borderRadius: color == null ? BorderRadius.circular(2) : null, // a one-sided border has no radius
        border: color == null ? null : Border(top: BorderSide(color: color, width: 3)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (icon != null)
          Padding(padding: const EdgeInsets.only(right: 2), child: Icon(icon, size: 10, color: color ?? p.text)),
        Flexible(
          child: Text(look.name,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: p.text)),
        ),
      ]),
    );
  }
}

/// Thin bar over the strips: layout menu and meter mode.
class MixerBar extends ConsumerStatefulWidget {
  const MixerBar({super.key});

  @override
  ConsumerState<MixerBar> createState() => _MixerBarState();
}

class _MixerBarState extends ConsumerState<MixerBar> {
  final _menu = MenuController();

  Widget _button(MusianPalette p, Key key, String text, String hint, VoidCallback onTap, {bool on = false}) =>
      MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref.read(hintProvider.notifier).show(hint),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 16,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? p.accent : p.contentAlt,
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(text, style: TextStyle(fontSize: 9, color: on ? Colors.white : p.text)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final v = ref.watch(mixerViewProvider);
    final view = ref.read(mixerViewProvider.notifier);
    return Container(
      height: 21,
      color: p.panel,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Row(children: [
        MenuAnchor(
          controller: _menu,
          menuChildren: [
            const MenuCaption('Layout'),
            for (final l in MixerLayout.values)
              MenuItemButton(
                key: Key('mixLayout-${l.name}'),
                leadingIcon: MenuMark.radio(l == v.layout),
                onPressed: () => view.setLayout(l),
                child: Text(l.label),
              ),
          ],
          child: _button(p, const Key('mixLayout'), '${v.layout.label} ▾', 'Tamanho das faixas do Mixer',
              () => _menu.isOpen ? _menu.close() : _menu.open()),
        ),
        const SizedBox(width: 5),
        _button(p, const Key('mixWave'), 'Onda', 'Medidores: pico ou forma de onda (Alt+W)', view.toggleWave,
            on: v.wave),
      ]),
    );
  }
}
