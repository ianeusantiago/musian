import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/hint.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../chrome/glass_panel.dart';
import '../windows/internal_window.dart';
import '../windows/window_manager.dart';
import 'browser_panel.dart';
import 'menu_bar.dart';
import 'playlist.dart';
import 'toolbar.dart';

/// Root desktop layout (mockup v4) plus FL Studio shortcuts:
/// Space play/stop, Ctrl+Space pause, L PAT/SONG, F5 playlist, F6 Channel Rack, F7 Piano Roll, F9 Mixer,
/// Ctrl+O import audio.
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final _meter = ValueNotifier<(double, double)>((0, 0));
  final _rootFocus = FocusNode(debugLabel: 'shell');
  final _playlistFocus = FocusNode(debugLabel: 'playlist');

  void _onTick(Duration _) {
    ref.read(projectProvider.notifier).tick();
    final (l, r) = ref.read(engineProvider).masterPeak();
    final (pl, pr) = _meter.value;
    // Instant attack, smooth release.
    _meter.value = (math.max(l, pl * 0.9), math.max(r, pr * 0.9));
  }

  @override
  void dispose() {
    _ticker.dispose();
    _meter.dispose();
    _rootFocus.dispose();
    _playlistFocus.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    try {
      await ref.read(projectProvider.notifier).importAudio();
    } on MusianLoadException {
      if (!mounted) return;
      ref.read(hintProvider.notifier).show('Não foi possível abrir este arquivo');
    }
  }

  void _toggle(WindowKind k) => ref.read(windowManagerProvider.notifier).toggle(k);

  @override
  Widget build(BuildContext context) {
    ref.listen(projectProvider.select((s) => s.isPlaying), (_, playing) {
      if (playing && !_ticker.isActive) {
        _ticker.start();
      } else if (!playing && _ticker.isActive) {
        _ticker.stop();
        _meter.value = (0, 0);
        ref.read(projectProvider.notifier).tick();
      }
    });
    final audioOk = ref.watch(projectProvider.select((s) => s.audioOk));
    final importing = ref.watch(projectProvider.select((s) => s.importing));
    final p = Theme.of(context).extension<MusianPalette>()!;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          final p = ref.read(projectProvider.notifier);
          ref.read(projectProvider).isPlaying ? p.stopToStart() : p.togglePlay();
        },
        const SingleActivator(LogicalKeyboardKey.space, control: true): () =>
            ref.read(projectProvider.notifier).pause(),
        const SingleActivator(LogicalKeyboardKey.keyL): () =>
            ref.read(projectProvider.notifier).toggleSongMode(),
        const SingleActivator(LogicalKeyboardKey.f5): _playlistFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.f6): () => _toggle(WindowKind.channelRack),
        const SingleActivator(LogicalKeyboardKey.f7): () => _toggle(WindowKind.pianoRoll),
        const SingleActivator(LogicalKeyboardKey.f9): () => _toggle(WindowKind.mixer),
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _import,
      },
      child: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        child: Scaffold(
          body: Stack(
            children: [
              Column(
                children: [
                  // One seamless glass piece: menu + transport (no seam between them).
                  GlassPanel(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ShellMenuBar(
                          onImport: _import,
                          onFocusPlaylist: _playlistFocus.requestFocus,
                        ),
                        ShellToolbar(meter: _meter),
                      ],
                    ),
                  ),
                  if (!audioOk) const _AudioBanner(),
                  if (importing) LinearProgressIndicator(minHeight: 2, color: p.accent),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const BrowserPanel(),
                        Expanded(
                          child: WindowWorkspace(
                            background: Playlist(focusNode: _playlistFocus),
                            windows: const {
                              WindowKind.channelRack: WindowSpec(
                                title: 'Channel Rack',
                                child: _Soon(),
                              ),
                              WindowKind.pianoRoll: WindowSpec(title: 'Piano Roll', child: _Soon()),
                              WindowKind.mixer: WindowSpec(title: 'Mixer', child: _Soon()),
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Soon extends StatelessWidget {
  const _Soon();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return ColoredBox(
      color: p.content,
      child: Center(
        child: Text('em breve', style: TextStyle(color: p.textMuted)),
      ),
    );
  }
}

/// Thin, non-blocking notice shown when the audio device is down.
class _AudioBanner extends ConsumerWidget {
  const _AudioBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return MouseRegion(
      key: const Key('audioBanner'),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(projectProvider.notifier).retryAudio(),
        child: Container(
          color: p.panel,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          child: Row(
            children: [
              Icon(Icons.volume_off_rounded, size: 16, color: p.record),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Áudio indisponível — clique para tentar novamente',
                  style: TextStyle(fontSize: 12, color: p.text),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
