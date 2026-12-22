import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/app_settings.dart';
import '../../state/file_search.dart';
import '../../state/hint.dart';
import '../../state/sample_preview.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import '../controls/knob.dart';
import '../widgets/waveform.dart';

/// `0:03,25`, or `1:02:03,00` from an hour on.
String formatSeconds(double s) {
  final cents = (s * 100).round();
  String two(int v) => '$v'.padLeft(2, '0');
  final h = cents ~/ 360000, m = cents ~/ 6000 % 60;
  final rest = '${two(cents ~/ 100 % 60)},${two(cents % 100)}';
  return h > 0 ? '$h:${two(m)}:$rest' : '$m:$rest';
}

String describeFile(FileOverview o) {
  final khz = o.rate / 1000;
  final rate = khz == khz.roundToDouble() ? '${khz.round()}' : khz.toStringAsFixed(1).replaceFirst('.', ',');
  final channels = switch (o.channels) { 1 => 'mono', 2 => 'estéreo', final n => '$n canais' };
  return '${formatSeconds(o.seconds)}  ·  $rate kHz  ·  $channels';
}

/// Bottom of the Browser: waveform and facts of the selected file, its level
/// and whether a click plays.
class PreviewFooter extends ConsumerStatefulWidget {
  const PreviewFooter({super.key});

  @override
  ConsumerState<PreviewFooter> createState() => _PreviewFooterState();
}

class _PreviewFooterState extends ConsumerState<PreviewFooter> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => ref.read(samplePreviewProvider.notifier).tick());

  @override
  void initState() {
    super.initState();
    ref.listenManual(samplePreviewProvider.select((s) => s.playing), (_, on) {
      if (on && !_ticker.isActive) _ticker.start();
      if (!on && _ticker.isActive) _ticker.stop();
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  Widget _hinted(String text, Widget child) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref.read(hintProvider.notifier).show(text),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final s = ref.watch(samplePreviewProvider);
    final preview = ref.read(samplePreviewProvider.notifier);
    ref.watch(appSettingsProvider.select((x) => (
          x.get(kBrowserSettings, 'previewVolume', .8),
          x.get(kBrowserSettings, 'previewOnClick', true),
        )));
    final o = s.overview;
    final muted = TextStyle(fontSize: 10, color: p.textMuted);
    void toggle() => s.path == null ? null : preview.toggle(s.path!);
    return Container(
      key: const Key('previewFooter'),
      height: 92,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
      decoration: BoxDecoration(color: p.panel, border: Border(top: BorderSide(color: p.gridLine))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _hinted(
              s.playing ? 'Clique: parar' : 'Clique: ouvir o arquivo selecionado',
              GestureDetector(
                key: const Key('previewWave'),
                behavior: HitTestBehavior.opaque,
                onTap: toggle,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: p.contentAlt, borderRadius: BorderRadius.circular(3)),
                  child: o == null
                      ? const SizedBox.expand()
                      : LayoutBuilder(
                          builder: (context, box) => Stack(children: [
                            Positioned.fill(child: Waveform(peaks: o.peaks, color: p.accent)),
                            if (s.playing && o.seconds > 0)
                              Positioned(
                                left: box.maxWidth * (s.seconds / o.seconds).clamp(0.0, 1.0),
                                top: 0,
                                bottom: 0,
                                width: 1,
                                child: ColoredBox(color: p.record),
                              ),
                          ]),
                        ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            s.path == null ? 'Nenhum arquivo selecionado' : fileName(s.path!),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: s.path == null ? p.textMuted : p.text),
          ),
          Text(
            s.error ?? (o == null ? '' : describeFile(o)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: s.error == null ? muted : muted.copyWith(color: p.record),
          ),
          SizedBox(
            height: 22,
            child: Row(
              children: [
                _hinted(
                  'Volume da prévia  |  Duplo clique: 80%',
                  Knob(
                    key: const Key('previewVolume'),
                    value: preview.volume,
                    defaultValue: .8,
                    size: 18,
                    color: KnobColor.yellow,
                    onChanged: (v) {
                      preview.setVolume(v);
                      ref.read(hintProvider.notifier).show('Volume da prévia: ${(v * 100).round()}%');
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _hinted(
                    'Tocar cada sample clicado',
                    GestureDetector(
                      key: const Key('previewOnClick'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => preview.setOnClick(!preview.onClick),
                      child: Row(children: [
                        MenuMark.check(preview.onClick),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text('Ouvir ao clicar',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.text)),
                        ),
                      ]),
                    ),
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
