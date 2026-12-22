import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/audio_editor.dart';
import '../../state/autosave.dart';
import '../audio_editor/audio_editor_window.dart';
import '../automation/automation_window.dart';
import '../../engine/engine_api.dart';
import '../../state/channel_rack.dart';
import '../../state/export.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/mixer.dart';
import '../../state/patterns.dart';
import '../../state/playlist_view.dart';
import '../../state/project_file.dart';
import '../../state/project_state.dart';
import '../../state/recording.dart';
import '../../state/save_dialog.dart';
import '../../state/templates.dart';
import '../../theme/musian_theme.dart';
import '../channel_rack/channel_rack.dart';
import '../chrome/glass_panel.dart';
import '../controls/musian_dialog.dart';
import '../export/export_window.dart';
import '../fx/effect_window.dart';
import '../mixer/mixer.dart';
import '../piano_roll/piano_roll.dart';
import '../playlist/playlist.dart';
import '../channel_settings/channel_settings_window.dart';
import '../synth/synth_window.dart';
import '../windows/internal_window.dart';
import '../windows/window_manager.dart';
import 'browser_panel.dart';
import 'menu_bar.dart';
import 'recovery_panel.dart';
import 'toolbar.dart';

/// Root desktop layout (mockup v4) plus FL Studio shortcuts:
/// Space play/stop, Ctrl+Space pause, L PAT/SONG, F5 playlist, F6 Channel Rack, F7 Piano Roll, F9 Mixer,
/// F4 next empty pattern, Ctrl+R export, Ctrl+N new, Ctrl+O open, Ctrl+S save, Ctrl+Shift+S save as, Ctrl+I import audio.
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
  late final AppLifecycleListener _lifecycle =
      AppLifecycleListener(onExitRequested: _onExitRequested);

  @override
  void initState() {
    super.initState();
    _lifecycle; // created now so the close button is intercepted
    ref.listenManual(projectFileProvider.select((f) => f.title),
        (_, t) => ref.read(windowTitleProvider)(t), fireImmediately: true);
  }

  /// Closing the window or replacing the project: one at a time.
  bool _leaving = false;

  Future<AppExitResponse> _onExitRequested() async {
    if (_leaving) return AppExitResponse.cancel;
    _leaving = true;
    try {
      return await _mayExit() ? AppExitResponse.exit : AppExitResponse.cancel;
    } finally {
      _leaving = false;
    }
  }

  Future<bool> _mayExit() async {
    final gate = ref.read(saveGateProvider);
    final hint = ref.read(hintProvider.notifier);
    while (mounted) {
      if (gate.open) {
        hint.show('Feche a janela de salvar antes de sair');
        return false;
      }
      if (ref.read(exportProvider).busy) {
        hint.show('Exportação em andamento: espere ou cancele antes de sair');
        return false;
      }
      if (gate.writing) {
        hint.show('Terminando de salvar…', duration: const Duration(minutes: 1));
        // Its own message says what went wrong: stay to show it.
        if (!await gate.settled()) return false;
        continue;
      }
      if (ref.read(projectFileProvider).busy) {
        hint.show(kProjectBusy);
        return false;
      }
      final agreed = await _confirmDiscard();
      if (agreed == null || !mounted) return false;
      if (!_stillAgreed(agreed) || gate.open || gate.writing || ref.read(exportProvider).busy) continue;
      await ref.read(autosaveProvider.notifier).closeCleanly();
      return true;
    }
    return false;
  }

  /// Nothing was edited since the user [agreed] to lose the project.
  bool _stillAgreed(int agreed) =>
      _file.edits == agreed && !(ref.read(audioEditorProvider)?.dirty ?? false);

  /// Runs [act], which replaces the project, once the user agreed to lose it
  /// as it is by then: [prepare] (a dialog; false gives up) and the safety
  /// copy take time, and work done meanwhile is asked about again.
  Future<void> _replaceProject(Future<void> Function() act, {Future<bool> Function()? prepare}) async {
    if (_leaving) return;
    if (ref.read(projectFileProvider).busy) {
      ref.read(hintProvider.notifier).show(kProjectBusy);
      return;
    }
    _leaving = true;
    try {
      var agreed = await _confirmDiscard();
      if (agreed == null) return;
      if (prepare != null && !await prepare()) return;
      while (mounted) {
        if (!_stillAgreed(agreed!)) {
          agreed = await _confirmDiscard();
          if (agreed == null || !mounted) return;
        }
        await _keepCopy();
        if (!mounted) return;
        if (_stillAgreed(agreed)) return await act();
      }
    } finally {
      _leaving = false;
    }
  }

  /// Even work the user chose not to save stays among the automatic copies.
  Future<void> _keepCopy() => ref.read(autosaveProvider.notifier).now();

  ProjectFile get _file => ref.read(projectFileProvider.notifier);

  /// Whether the current project may be replaced: clean, saved, or the user
  /// chose "Não salvar". Null when not, else the [ProjectFile.edits] this is
  /// about.
  Future<int?> _confirmDiscard() async {
    final ed = ref.read(audioEditorProvider);
    void Function()? discardEditor;
    if (ed != null && ed.dirty) {
      final notifier = ref.read(audioEditorProvider.notifier);
      final choice = await showEditorChangesPrompt(context, ed.name);
      switch (choice) {
        case UnsavedChoice.save:
          if (!await notifier.applyChanges()) return null;
        case UnsavedChoice.discard:
          discardEditor = notifier.closeNow; // only once the project prompt agrees too
        case UnsavedChoice.cancel:
          return null;
      }
    }
    if (!await _confirmProject()) return null;
    discardEditor?.call();
    return _file.edits;
  }

  Future<bool> _confirmProject() async {
    if (!mounted) return false;
    while (true) {
      final f = ref.read(projectFileProvider);
      if (!f.dirty) return true;
      switch (await showUnsavedPrompt(context, f.name)) {
        case UnsavedChoice.save:
          // Edits made while it was written leave it dirty: ask about them.
          if (!await _file.save() || !mounted) return false;
        case UnsavedChoice.discard:
          return true;
        case UnsavedChoice.cancel:
          return false;
      }
    }
  }

  Future<void> _newProject() => _replaceProject(_file.newProject);

  Future<void> _openProject([String? path]) async {
    var p = path;
    await _replaceProject(
      () => _file.open(p!),
      prepare: () async => (p ??= await ref.read(projectOpenPickerProvider)()) != null,
    );
  }

  Future<void> _newFromTemplate(TemplateInfo t) =>
      _replaceProject(() => ref.read(templatesProvider.notifier).open(t));

  /// Mixer meters are polled at 30 Hz.
  static const _meterPeriod = Duration(microseconds: 33333);

  void _onTick(Duration elapsed) {
    ref.read(projectProvider.notifier).tick();
    ref.read(recordingProvider.notifier).tick();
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
    _lifecycle.dispose();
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
    final clips = [
      for (final id in ref.read(playlistViewProvider).selection)
        if (!ps.clipLocked(id)) ?ps.clipById(id),
    ];
    if (clips.isEmpty) return;
    final start = clips.map((c) => c.info.startFrame).reduce(math.min);
    final end = clips.map((c) => c.endFrame).reduce(math.max);
    final cmd = DuplicateClipsCommand([for (final c in clips) c.info.id], end - start);
    if (ref.read(historyProvider.notifier).run(cmd)) {
      ref.read(playlistViewProvider.notifier).select(cmd.made(ps).toSet());
    }
  }

  void _deleteSelection() {
    final ps = ref.read(projectProvider.notifier);
    final sel = ref.read(playlistViewProvider).selection;
    final ids = [for (final id in sel) if (!ps.clipLocked(id)) id];
    if (ids.isEmpty) return;
    ref.read(historyProvider.notifier).run(DeleteClipsCommand(ids));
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
    // The Export window is modal: only Ctrl+R (focus it) works behind it.
    final modal = ref.watch(windowManagerProvider.select((l) => l.any((w) => w.kind == WindowKind.export)));
    // Nothing works behind the recovery question.
    final recovering = ref.watch(autosaveProvider.select((s) => s.offers.isNotEmpty));
    final openExport = const SingleActivator(LogicalKeyboardKey.keyR, control: true);
    void showExport() => ref.read(windowManagerProvider.notifier).open(WindowKind.export);
    return CallbackShortcuts(
      bindings: recovering ? const {} : modal ? {openExport: showExport} : {
        openExport: showExport,
        const SingleActivator(LogicalKeyboardKey.space, control: true): () =>
            ref.read(projectProvider.notifier).pause(),
        const SingleActivator(LogicalKeyboardKey.f5): _playlistFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.f6): () => _toggle(WindowKind.channelRack),
        const SingleActivator(LogicalKeyboardKey.f7): _togglePianoRoll,
        const SingleActivator(LogicalKeyboardKey.f9): () => _toggle(WindowKind.mixer),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): _import,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _newProject,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _openProject,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _file.save,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): _file.saveAs,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
            ref.read(historyProvider.notifier).undo(),
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
            ref.read(historyProvider.notifier).redo(),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): _duplicateSelection,
        const SingleActivator(LogicalKeyboardKey.delete): _deleteSelection,
      },
      // Bare keys never fire while a text field has focus (e.g. BPM editor).
      child: _BareKeys(
        bindings: modal || recovering ? const {} : {
          LogicalKeyboardKey.space: () {
            final p = ref.read(projectProvider.notifier);
            ref.read(projectProvider).isPlaying ? p.stopToStart() : p.togglePlay();
          },
          LogicalKeyboardKey.keyL: () => ref.read(projectProvider.notifier).toggleSongMode(),
          LogicalKeyboardKey.keyR: () => ref.read(recordingProvider.notifier).toggleRecord(),
          LogicalKeyboardKey.keyP: () => pv.setTool(PlaylistTool.draw),
          LogicalKeyboardKey.keyE: () => pv.setTool(PlaylistTool.select),
          LogicalKeyboardKey.keyC: () => pv.setTool(PlaylistTool.slice),
          LogicalKeyboardKey.keyD: () => pv.setTool(PlaylistTool.delete),
          LogicalKeyboardKey.keyT: () => pv.setTool(PlaylistTool.mute),
          LogicalKeyboardKey.f4: () => ref.read(patternsProvider.notifier).createNext(),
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
                            onNew: _newProject,
                            onOpen: _openProject,
                            onOpenRecent: _openProject,
                            onNewFromTemplate: _newFromTemplate,
                            onFocusPlaylist: _playlistFocus.requestFocus,
                            onExport: showExport,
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
                                WindowKind.synth: WindowSpec(
                                  title: synthWindowTitle(ref),
                                  child: const SynthWindowBody(),
                                ),
                                WindowKind.channelSettings: WindowSpec(
                                  title: channelSettingsTitle(ref),
                                  child: const ChannelSettingsBody(),
                                ),
                                WindowKind.automation: WindowSpec(
                                  title: automationWindowTitle(ref),
                                  child: const AutomationWindowBody(),
                                ),
                                WindowKind.audioEditor: WindowSpec(
                                  title: audioEditorWindowTitle(ref),
                                  child: const AudioEditorBody(),
                                ),
                                WindowKind.effect: WindowSpec(
                                  title: effectWindowTitle(ref),
                                  child: const EffectWindowBody(),
                                ),
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const ExportLayer(),
                const RecoveryLayer(),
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
