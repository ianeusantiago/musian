import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../engine/engine_api.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/mixer.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../channel_rack/channel_rack.dart';
import '../chrome/glass_panel.dart';
import '../mixer/mixer.dart';
import '../piano_roll/piano_roll.dart';
import '../playlist/playlist.dart';
import '../windows/internal_window.dart';
import '../windows/window_manager.dart';
import 'browser_panel.dart';
import 'menu_bar.dart';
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

  Duration _lastMeter = Duration.zero;

  /// Mixer meters are polled at 30 Hz.
  static const _meterPeriod = Duration(microseconds: 33333);

  void _onTick(Duration elapsed) {
    ref.read(projectProvider.notifier).tick();
    if (elapsed < _lastMeter) _lastMeter = Duration.zero;
    final dt = elapsed - _lastMeter;
    if (dt >= _meterPeriod) {
      _lastMeter = elapsed;
      ref.read(mixerMetersProvider).update(ref.read(engineProvider).mixerPeaks(), dt);
    }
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

  /// Ctrl+B: copies the selection to right after its end and selects the copies.
  void _duplicateSelection() {
    final ps = ref.read(projectProvider.notifier);
    final clips = [for (final id in ref.read(playlistViewProvider).selection) ?ps.clipById(id)];
    if (clips.isEmpty) return;
    final start = clips.map((c) => c.info.startFrame).reduce(math.min);
    final end = clips.map((c) => c.endFrame).reduce(math.max);
    final cmd = DuplicateClipsCommand([for (final c in clips) c.info.id], end - start);
    if (ref.read(historyProvider.notifier).run(cmd)) {
      ref.read(playlistViewProvider.notifier).select(cmd.made(ps).toSet());
    }
  }

  void _deleteSelection() {
    final sel = ref.read(playlistViewProvider).selection;
    if (sel.isEmpty) return;
    ref.read(historyProvider.notifier).run(DeleteClipsCommand(sel.toList()));
    ref.read(playlistViewProvider.notifier).clearSelection();
  }

  void _toggle(WindowKind k) => ref.read(windowManagerProvider.notifier).toggle(k);

  /// F7: toggles the Piano Roll for the selected channel.
  void _togglePianoRoll() {
    final wins = ref.read(windowManagerProvider);
    final top = wins.isEmpty ? null : wins.last;
    final showing = top?.kind == WindowKind.pianoRoll && !top!.minimized;
    if (!showing && ref.read(selectedChannelModelProvider) == null) {
      ref.read(hintProvider.notifier).show('Selecione um canal');
      return;
    }
    _toggle(WindowKind.pianoRoll);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(projectProvider.select((s) => s.isPlaying), (_, playing) {
      if (playing && !_ticker.isActive) {
        _ticker.start();
      } else if (!playing && _ticker.isActive) {
        _ticker.stop();
        _meter.value = (0, 0);
        _lastMeter = Duration.zero;
        ref.read(mixerMetersProvider).reset();
        ref.read(projectProvider.notifier).tick();
      }
    });
    final audioOk = ref.watch(projectProvider.select((s) => s.audioOk));
    final importing = ref.watch(projectProvider.select((s) => s.importing));
    final p = Theme.of(context).extension<MusianPalette>()!;
    final rollName = ref.watch(selectedChannelModelProvider.select((c) => c?.name));

    final pv = ref.read(playlistViewProvider.notifier);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space, control: true): () =>
            ref.read(projectProvider.notifier).pause(),
        const SingleActivator(LogicalKeyboardKey.f5): _playlistFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.f6): () => _toggle(WindowKind.channelRack),
        const SingleActivator(LogicalKeyboardKey.f7): _togglePianoRoll,
        const SingleActivator(LogicalKeyboardKey.f9): () => _toggle(WindowKind.mixer),
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _import,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
            ref.read(historyProvider.notifier).undo(),
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
            ref.read(historyProvider.notifier).redo(),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): _duplicateSelection,
        const SingleActivator(LogicalKeyboardKey.delete): _deleteSelection,
      },
      // Bare keys never fire while a text field has focus (e.g. BPM editor).
      child: _BareKeys(
        bindings: {
          LogicalKeyboardKey.space: () {
            final p = ref.read(projectProvider.notifier);
            ref.read(projectProvider).isPlaying ? p.stopToStart() : p.togglePlay();
          },
          LogicalKeyboardKey.keyL: () => ref.read(projectProvider.notifier).toggleSongMode(),
          LogicalKeyboardKey.keyP: () => pv.setTool(PlaylistTool.draw),
          LogicalKeyboardKey.keyE: () => pv.setTool(PlaylistTool.select),
          LogicalKeyboardKey.keyC: () => pv.setTool(PlaylistTool.slice),
          LogicalKeyboardKey.keyD: () => pv.setTool(PlaylistTool.delete),
          LogicalKeyboardKey.keyT: () => pv.setTool(PlaylistTool.mute),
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
                              windows: {
                                WindowKind.channelRack: const WindowSpec(
                                  title: 'Channel Rack',
                                  child: ChannelRackView(),
                                ),
                                WindowKind.pianoRoll: WindowSpec(
                                  title: rollName == null ? 'Piano Roll' : 'Piano Roll – $rollName',
                                  child: const PianoRollPanel(),
                                ),
                                WindowKind.mixer: const WindowSpec(title: 'Mixer', child: MixerView()),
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
      ),
    );
  }
}

/// Handles unmodified single-key shortcuts, but only when no text field has
/// focus (CallbackShortcuts would swallow the typed character).
class _BareKeys extends StatelessWidget {
  const _BareKeys({required this.bindings, required this.child});
  final Map<LogicalKeyboardKey, VoidCallback> bindings;
  final Widget child;

  static bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final kb = HardwareKeyboard.instance;
      if (kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed || kb.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      final cb = bindings[event.logicalKey];
      if (cb == null || _typing) return KeyEventResult.ignored;
      cb();
      return KeyEventResult.handled;
    },
    child: child,
  );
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
