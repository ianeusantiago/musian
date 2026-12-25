import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_settings.dart';
import '../../state/markers.dart';
import '../../state/project_state.dart';
import '../../state/visuals.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart' show WindowKind;
import 'look.dart';

/// "2:3:00": bar, beat (from 1) and tick of the beat.
String barsText(double tick, BarMap bars) {
  final t = tick < 0 ? 0 : (tick + 1e-6).floor();
  final bar = bars.barAt(t), start = bars.barStart(bar), beat = bars.beatTicksAt(t);
  return '${bar + 1}:${(t - start) ~/ beat + 1}:${((t - start) % beat).toString().padLeft(2, '0')}';
}

/// "1:01:50": minutes, seconds and hundredths.
String timeText(int frames, int sampleRate) {
  final cs = frames * 100 ~/ sampleRate;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${cs ~/ 6000}:${two(cs ~/ 100 % 60)}:${two(cs % 100)}';
}

/// The song position as a clock shows it. In PAT the pattern has no time
/// signature changes.
String clockText(WidgetRef ref, {required bool bars}) {
  if (!bars) {
    final (at, rate) = ref.watch(projectProvider.select((s) => (s.positionRealFrames, s.sampleRate)));
    return timeText(at, rate);
  }
  final tick =
      ref.watch(projectProvider.select((s) => s.positionFrames * s.bpm * 96 / 60 / s.sampleRate));
  final song = ref.watch(projectProvider.select((s) => s.songMode));
  if (song) ref.watch(markersProvider);
  return barsText(tick, song ? ref.read(markersProvider.notifier).bars : BarMap.fourFour);
}

/// Relógio grande: the position as large as the window; a click changes
/// between bars and time.
class BigClock extends ConsumerWidget {
  const BigClock({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final look = VisualLook.of(context);
    final bars = ref.watch(appSettingsProvider.select((s) => s.get(kVisualSettings, 'clockBars', true)));
    final shown = ref.watch(visualShownProvider(WindowKind.clock));
    return ColoredBox(
      color: p.panel,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => ref.read(appSettingsProvider.notifier).set(kVisualSettings, 'clockBars', !bars),
            child: GlassScreen(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
                child: Column(children: [
                  Expanded(
                    child: FittedBox(
                      child: shown
                          ? Consumer(
                              builder: (context, ref, _) => Text(
                                clockText(ref, bars: bars),
                                key: const Key('bigClock'),
                                style: musianMono.copyWith(
                                  fontSize: 72,
                                  height: 1.1,
                                  color: look.line,
                                  shadows: [Shadow(color: look.glow, blurRadius: 14)],
                                ),
                              ),
                            )
                          : const SizedBox(width: 1, height: 1),
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(bars ? 'COMPASSO : TEMPO : TICK' : 'MIN : SEG : CENTÉSIMO',
                        style: TextStyle(fontSize: 9, letterSpacing: 1.6, color: look.label)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
