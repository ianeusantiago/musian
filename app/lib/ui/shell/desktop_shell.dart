import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_settings.dart';
import '../../state/audio_editor.dart';
import '../../state/autosave.dart';
import '../../state/browser.dart' show ProjectPlace, musianFoldersProvider, templateAt;
import '../audio_editor/audio_editor_window.dart';
import '../automation/automation_window.dart';
import '../../engine/engine_api.dart';
import '../../state/channel_rack.dart';
import '../../state/controller_links.dart';
import '../../state/edit_commands.dart';
import '../../state/export.dart';
import '../../state/file_search.dart' show fileName;
import '../../state/force_exit.dart';
import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/midi_io.dart';
import '../../state/mixer.dart';
import '../../state/note_recording.dart';
import '../../state/patterns.dart';
import '../../state/playlist_view.dart';
import '../../state/project_file.dart';
import '../../state/project_state.dart';
import '../../state/recording.dart';
import '../../state/sample_preview.dart' show kBrowserSettings;
import '../../state/save_dialog.dart';
import '../../state/shortcuts.dart';
import '../../state/startup.dart' show startMarkProvider;
import '../../state/templates.dart';
import '../../state/typing_piano.dart';
import '../../theme/musian_theme.dart';
import '../browser/browser_panel.dart';
import '../browser/browser_tree.dart' show BrowserActions;
import '../browser/plugin_picker.dart';
import '../channel_rack/channel_rack.dart';
import '../chrome/glass_panel.dart';
import '../controls/musian_dialog.dart';
import '../controls/typing.dart';
import '../export/export_window.dart';
import '../fx/effect_window.dart';
import '../fx/preset_arrows.dart';
import '../mixer/mixer.dart';
import '../piano_roll/piano_roll.dart';
import '../playlist/playlist.dart';
import '../channel_settings/channel_settings_window.dart';
import '../instruments/instrument_window.dart';
import '../settings/settings_window.dart';
import '../synth/synth_window.dart';
import '../visuals/clock_window.dart';
import '../visuals/performance_window.dart';
import '../visuals/scenes.dart';
import '../../state/visuals.dart' show scenesProvider;
import '../windows/internal_window.dart';
import '../windows/window_manager.dart';
import 'menu_bar.dart';
import 'recovery_panel.dart';
import 'shell_panel.dart';
import 'toolbar.dart';

/// How long work may hold the window open before closing anyway is offered.
const _kStuck = Duration(seconds: 10);

/// Root desktop layout (mockup v4) with the general keys of [kShortcuts].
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
  final _browserFocus = FocusNode(debugLabel: 'browser');

  Duration _lastMeter = Duration.zero;
  late final AppLifecycleListener _lifecycle =
      AppLifecycleListener(onExitRequested: _onExitRequested);

  @override
  void initState() {
    super.initState();
    _lifecycle; // created now so the close button is intercepted
    FocusManager.instance.addListener(_trackFocus);
    ref.listenManual(projectFileProvider.select((f) => f.title),
        (_, t) => ref.read(windowTitleProvider)(t), fireImmediately: true);
  }

  /// Closing the window or replacing the project: one at a time.
  bool _exiting = false;
  bool _replacing = false;

  /// Questions of [_ask] on screen.
  int _questions = 0;

  /// What the last request to close was refused for, and how long ago: once
  /// the timer has run out, the next request may force it.
  String? _refusedFor;
  Timer? _refusedTimer;

  Future<T> _ask<T>(Future<T> Function() show) async {
    _questions++;
    ref.read(scenesProvider.notifier).close(); // they would cover the question
    try {
      return await show();
    } finally {
      _questions--;
    }
  }

  Future<AppExitResponse> _onExitRequested() async {
    if (_exiting || _questions > 0) return AppExitResponse.cancel;
    _exiting = true;
    try {
      return await _mayExit() ? AppExitResponse.exit : AppExitResponse.cancel;
    } finally {
      _exiting = false;
    }
  }

  /// Why the window cannot close now, as a hint and as a sentence.
  ({String hint, String what})? _refusal() {
    if (ref.read(saveGateProvider).open) {
      return (hint: 'Feche a janela de salvar antes de sair', what: 'A janela de salvar ainda está aberta.');
    }
    if (ref.read(exportProvider).busy) {
      return (
        hint: 'Exportação em andamento: espere ou cancele antes de sair',
        what: 'A exportação ainda está em andamento.'
      );
    }
    if (ref.read(saveGateProvider).writing) return null; // waited for
    if (_replacing || ref.read(projectFileProvider).busy) {
      return (hint: 'Um projeto está sendo aberto: espere para sair', what: 'Um projeto ainda está sendo aberto.');
    }
    return null;
  }

  Future<bool> _mayExit() async {
    final gate = ref.read(saveGateProvider);
    final hint = ref.read(hintProvider.notifier);
    final rec = ref.read(recordingProvider.notifier);
    while (mounted) {
      if (_refusal() case final no?) {
        final again = _refusedFor == no.what;
        if (again && !(_refusedTimer?.isActive ?? false)) {
          if (await _askForce(no.what, () => _refusal() != null)) continue; // free by now
          return false;
        }
        hint.show(no.hint);
        if (!again) {
          _refusedFor = no.what;
          _refusedTimer?.cancel();
          _refusedTimer = Timer(_kStuck, () {});
        }
        return false;
      }
      _refusedFor = null;
      _refusedTimer?.cancel();
      if (rec.live) {
        if (!await _ask(() => showStopRecordingPrompt(context))) return false;
        rec.stopAndKeep();
        continue;
      }
      if (gate.writing) {
        hint.show('Terminando de salvar…', duration: const Duration(minutes: 1));
        // Its own message says what went wrong: stay to show it.
        if (!await _orForce(gate.settled())) return false;
        continue;
      }
      if (_history.busy) {
        if (!await _undone()) return false;
        continue;
      }
      final agreed = await _confirmDiscard();
      if (agreed == null || !mounted) return false;
      if (!_stillAgreed(agreed) || gate.writing || _history.busy || rec.live || _refusal() != null) continue;
      await ref.read(appSettingsProvider.notifier).close();
      await ref.read(autosaveProvider.notifier).closeCleanly();
      ref.read(startMarkProvider).clear();
      return true;
    }
    return false;
  }

  /// Waits for [work], which holds the closing back. Every [_kStuck] it offers
  /// to close anyway; the offer goes away when the work ends. The time the user
  /// takes to choose a file's name does not count.
  Future<T> _orForce<T>(Future<T> work,
      {String what = 'Um arquivo ainda está sendo salvo.', bool writing = true}) async {
    if (!_exiting) return work;
    BuildContext? dialog;
    Timer? timer;
    var done = false;
    const step = Duration(seconds: 1);
    var waited = Duration.zero;
    void arm() => timer = Timer(step, () async {
          if (!mounted) return;
          waited = ref.read(saveGateProvider).open ? Duration.zero : waited + step;
          if (waited < _kStuck) return arm();
          waited = Duration.zero;
          await _askForce(what, () => !done, writing: writing, shown: (c) => dialog = c);
          dialog = null;
          if (!done && mounted) arm();
        });
    arm();
    try {
      return await work;
    } finally {
      done = true;
      timer?.cancel();
      if (dialog case final d? when d.mounted) Navigator.of(d).pop();
    }
  }

  /// What closing now would lose.
  List<String> _unsaved() => [
        if (ref.read(projectFileProvider).dirty) 'as alterações do projeto',
        if (_history.busy) 'o que está sendo desfeito ou refeito',
        if (_recording.unplaced)
          'a gravação que ainda não entrou no projeto (o que já foi gravado fica na pasta Gravações)',
        if (ref.read(audioEditorProvider) case final ed? when ed.dirty)
          'as edições de "${ed.name}" no editor de áudio',
      ];

  /// Asks whether to close in spite of [what], and does it unless that is no
  /// longer so ([still]): then true, and closing goes on as usual. Unsaved work
  /// counts as lost in a crash, so its last copy is offered next time.
  Future<bool> _askForce(String what, bool Function() still,
      {bool writing = true, void Function(BuildContext)? shown}) async {
    if (!mounted) return false;
    if (!await _ask(() => showCloseAnywayPrompt(context, what,
        unsaved: _unsaved(), copy: ref.read(projectFileProvider).dirty, writing: writing, shown: shown))) {
      return false;
    }
    if (!mounted) return false;
    if (!still()) return true;
    if (_unsaved().isEmpty) await ref.read(autosaveProvider.notifier).closeCleanly();
    ref.read(forceExitProvider)();
    return false;
  }

  /// Nothing was edited since the user [agreed] to lose the project.
  bool _stillAgreed(int agreed) =>
      _file.edits == agreed && !(ref.read(audioEditorProvider)?.dirty ?? false);

  /// Runs [act], which replaces the project, once the user agreed to lose it
  /// as it is by then: [prepare] (a dialog; false gives up) and the safety
  /// copy take time, and work done meanwhile is asked about again.
  Future<void> _replaceProject(Future<void> Function() act, {Future<bool> Function()? prepare}) async {
    if (_exiting || _replacing) return;
    if (ref.read(projectFileProvider).busy) {
      ref.read(hintProvider.notifier).show(kProjectBusy);
      return;
    }
    _replacing = true;
    try {
      if (!await _keepTake()) return;
      var agreed = await _confirmDiscard();
      if (agreed == null) return;
      if (prepare != null && !await prepare()) return;
      while (mounted) {
        if (!await _keepTake()) return;
        if (!_stillAgreed(agreed!)) {
          agreed = await _confirmDiscard();
          if (agreed == null || !mounted) return;
        }
        await _keepCopy();
        if (!mounted) return;
        if (_stillAgreed(agreed) && _ready) return await act();
      }
    } finally {
      _replacing = false;
    }
  }

  History get _history => ref.read(historyProvider.notifier);

  /// Waits for an undo or redo that is still loading audio; false when it was
  /// left incomplete (its own message says so).
  Future<bool> _undone() => _orForce(_history.settled(),
      what: 'O áudio de um desfazer ou refazer ainda está carregando.', writing: false);

  Recording get _recording => ref.read(recordingProvider.notifier);

  /// Waits for a pending undo or redo, asks to stop a recording and waits until
  /// its take is in the project;
  /// false when the user cancels, the take failed (its own message says so) or
  /// its writer is stuck: the take stays pending.
  Future<bool> _keepTake() async {
    const wait = 'Guardando a gravação…';
    while (mounted) {
      if (_recording.live) {
        if (!await _ask(() => showStopRecordingPrompt(context))) return false;
        if (!mounted) return false;
        _recording.stopAndKeep();
      }
      if (!_recording.unplaced) {
        if (!_history.busy) return true;
        if (!await _undone()) return false;
        continue;
      }
      ref.read(hintProvider.notifier).show(wait, duration: const Duration(minutes: 1));
      final kept = await _recording.placed().timeout(_kStuck, onTimeout: () {
        if (mounted) ref.read(hintProvider.notifier).show(kRecordTimeoutHint);
        return false;
      });
      if (!mounted) return false;
      if (ref.read(hintProvider) == wait) ref.read(hintProvider.notifier).clear();
      if (!kept) return false;
    }
    return false;
  }

  /// Nothing is on its way into the project.
  bool get _ready => !_recording.unplaced && !_history.busy;

  Future<void> _importMidi([String? file]) async {
    if (!_midiFree() || !await _keepTake() || !mounted) return;
    await ref.read(midiIoProvider).importFile(file: file, ready: () async {
      while (mounted) {
        if (!_midiFree() || !await _keepTake() || !mounted) return false;
        await _keepCopy();
        if (mounted && _ready) return _midiFree();
      }
      return false;
    });
  }

  /// Not while the project is being replaced or the app is closing.
  bool _midiFree() {
    if (!_exiting && !_replacing) return true;
    ref.read(hintProvider.notifier).show(kProjectBusy);
    return false;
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
      final choice = await _ask(() => showEditorChangesPrompt(context, ed.name));
      switch (choice) {
        case UnsavedChoice.save:
          if (!await _orForce(notifier.applyChanges())) return null;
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
      switch (await _ask(() => showUnsavedPrompt(context, f.name))) {
        case UnsavedChoice.save:
          // Edits made while it was written leave it dirty: ask about them.
          if (!await _orForce(_file.save()) || !mounted) return false;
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
    late ProjectPlace place;
    await _replaceProject(
      () => switch (place) {
        ProjectPlace.project => _file.open(p!),
        ProjectPlace.template => ref.read(templatesProvider.notifier).open(templateAt(p!)),
        ProjectPlace.copy => _openCopyNow(p!),
      },
      prepare: () async {
        p ??= await ref.read(projectOpenPickerProvider)();
        if (p == null) return false;
        place = await ref.read(musianFoldersProvider.notifier).placeOf(p!);
        return true;
      },
    );
  }

  Future<void> _newFromTemplate(TemplateInfo t) =>
      _replaceProject(() => ref.read(templatesProvider.notifier).open(t));

  /// An automatic copy opens without a file: saving asks where.
  Future<void> _openCopy(String path) => _replaceProject(() => _openCopyNow(path));

  Future<bool> _openCopyNow(String path) =>
      _file.openCopy(path, label: parseCopyName(fileName(path))?.name, dirty: true);

  /// Alt+F8: shows the Browser with the keyboard on it, or hides it.
  void _toggleBrowser() {
    final show = !ref.read(browserVisibleProvider);
    ref.read(appSettingsProvider.notifier).set(kBrowserSettings, 'visible', show);
    if (show) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _browserFocus.requestFocus();
      });
    }
  }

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
    FocusManager.instance.removeListener(_trackFocus);
    _ticker.dispose();
    _refusedTimer?.cancel();
    _lifecycle.dispose();
    _meter.dispose();
    _rootFocus.dispose();
    _playlistFocus.dispose();
    _browserFocus.dispose();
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

  /// The keys do what the Editar menu would, on what has the keyboard.
  void _editFocused(EditAction a) {
    final f = ref.read(editFocusProvider);
    // The Channel Rack has its own keys for these two.
    if (f.target == EditTarget.channelRack && (a == EditAction.duplicate || a == EditAction.delete)) return;
    ref.read(editCommandsProvider).run(a, f);
  }

  /// Keeps where the keyboard is for the Editar menu, which takes it away.
  void _trackFocus() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (!mounted || ctx == null || !ctx.mounted) return;
    if (ctx.findAncestorWidgetOfExactType<ShellMenuBar>() != null) return;
    final EditFocus f;
    if (isTypingText) {
      f = (target: EditTarget.text, text: ctx.findAncestorStateOfType<EditableTextState>());
    } else if (_browserFocus.hasFocus || ctx.findAncestorWidgetOfExactType<PluginPickerLayer>() != null) {
      f = (target: EditTarget.none, text: null);
    } else {
      f = (
        target: switch (ctx.findAncestorWidgetOfExactType<InternalWindow>()?.kind) {
          null => EditTarget.playlist,
          WindowKind.pianoRoll => EditTarget.pianoRoll,
          WindowKind.channelRack => EditTarget.channelRack,
          WindowKind.audioEditor => EditTarget.audioEditor,
          _ => EditTarget.none,
        },
        text: null
      );
    }
    ref.read(editFocusProvider.notifier).set(f);
  }

  /// F12. An audio editor with changes asks first and stays.
  void _closeAll() {
    ref.read(windowManagerProvider.notifier).closeAll();
    _playlistFocus.requestFocus();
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
    // Nothing works behind the recovery question or a panel of Ajuda.
    final covered = ref.watch(autosaveProvider.select((s) => s.offers.isNotEmpty)) ||
        ref.watch(shellPanelProvider.select((k) => k != null));
    ref.listen(autosaveProvider.select((s) => s.offers.isNotEmpty), (_, asks) {
      if (asks) ref.read(scenesProvider.notifier).close();
    });
    void showExport() => ref.read(windowManagerProvider.notifier).open(WindowKind.export);
    Map<SingleActivator, VoidCallback> keys(Map<String, VoidCallback> acts) =>
        {for (final MapEntry(key: id, value: act) in acts.entries) shortcutOf(id): act};
    return CallbackShortcuts(
      bindings: keys(covered ? const {} : modal ? {'export': showExport} : {
        'export': showExport,
        'pause': () => ref.read(projectProvider.notifier).pause(),
        'playlist': _playlistFocus.requestFocus,
        'channelRack': () => _toggle(WindowKind.channelRack),
        'pianoRoll': _togglePianoRoll,
        'mixer': () => _toggle(WindowKind.mixer),
        'settings': () => _toggle(WindowKind.settings),
        'projectSettings': () => toggleSettings(ref, 'project'),
        'picker': ref.read(pluginPickerProvider.notifier).toggle,
        'browser': _toggleBrowser,
        'clock': () => _toggle(WindowKind.clock),
        'performance': () => _toggle(WindowKind.performance),
        'scenes': () => ref.read(scenesProvider.notifier).open(),
        'closeAll': _closeAll,
        'typing': ref.read(typingPianoProvider.notifier).toggle,
        'waitNote': ref.read(noteRecordingProvider.notifier).toggleWait,
        'linkSeveral': ref.read(controllerLinksProvider.notifier).toggleSeveral,
        'import': _import,
        'new': _newProject,
        'open': _openProject,
        'save': _file.save,
        'saveAs': _file.saveAs,
      }),
      // Bare keys never fire while a text field has focus (e.g. BPM editor).
      child: _BareKeys(
        // Nor these: the field has its own.
        editing: keys(modal || covered ? const {} : {
          'undo': () => ref.read(historyProvider.notifier).undo(),
          'redo': () => ref.read(historyProvider.notifier).redo(),
          'cut': () => _editFocused(EditAction.cut),
          'copy': () => _editFocused(EditAction.copy),
          'paste': () => _editFocused(EditAction.paste),
          'selectAll': () => _editFocused(EditAction.selectAll),
          'duplicate': () => _editFocused(EditAction.duplicate),
          'delete': () => _editFocused(EditAction.delete),
        }),
        bindings: modal || covered ? const {} : {
          for (final MapEntry(key: id, value: act) in <String, VoidCallback>{
            'play': () {
              final p = ref.read(projectProvider.notifier);
              ref.read(projectProvider).isPlaying ? p.stopToStart() : p.togglePlay();
            },
            'song': () => ref.read(projectProvider.notifier).toggleSongMode(),
            'record': () => ref.read(recordingProvider.notifier).toggleRecord(),
            'plDraw': () => pv.setTool(PlaylistTool.draw),
            'plSelect': () => pv.setTool(PlaylistTool.select),
            'plSlice': () => pv.setTool(PlaylistTool.slice),
            'plDelete': () => pv.setTool(PlaylistTool.delete),
            'plMute': () => pv.setTool(PlaylistTool.mute),
            'nextPattern': () => ref.read(patternsProvider.notifier).createNext(),
            'renamePattern': () => ref.read(patternRenameRequestProvider.notifier).request(),
          }.entries)
            shortcutOf(id).trigger: act,
        },
        child: Focus(
          focusNode: _rootFocus,
          autofocus: true,
          child: Scaffold(
            body: Stack(
              children: [
                // Not painted below the scenes, which cover all of it.
                SizedBox.expand(child: Offstage(offstage: ref.watch(scenesProvider.select((s) => s != null)), child: Column(
                  children: [
                    // One seamless glass piece: menu + transport (no seam between them).
                    GlassPanel(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ShellMenuBar(
                            onImport: _import,
                            onImportMidi: _importMidi,
                            onNew: _newProject,
                            onOpen: _openProject,
                            onOpenRecent: _openProject,
                            onNewFromTemplate: _newFromTemplate,
                            onFocusPlaylist: _playlistFocus.requestFocus,
                            onToggleBrowser: _toggleBrowser,
                            onExport: showExport,
                            onCloseAll: _closeAll,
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
                          if (ref.watch(browserVisibleProvider))
                            BrowserPanel(
                              focusNode: _browserFocus,
                              actions: BrowserActions(
                                openProject: _openProject,
                                openCopy: _openCopy,
                                openTemplate: _newFromTemplate,
                                importMidi: _importMidi,
                              ),
                            ),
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
                                  actions: const InstrumentPresetArrows(synth: true),
                                  child: const SynthWindowBody(),
                                ),
                                WindowKind.instrument: WindowSpec(
                                  title: instrumentWindowTitle(ref),
                                  actions: const InstrumentPresetArrows(),
                                  child: const InstrumentWindowBody(),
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
                                WindowKind.settings:
                                    const WindowSpec(title: 'Configurações', child: SettingsWindowBody()),
                                WindowKind.effect: WindowSpec(
                                  title: effectWindowTitle(ref),
                                  actions: const EffectPresetArrows(),
                                  child: const EffectWindowBody(),
                                ),
                                WindowKind.clock: const WindowSpec(title: 'Relógio grande', child: BigClock()),
                                WindowKind.performance:
                                    const WindowSpec(title: 'Monitor de desempenho', child: PerformanceMonitor()),
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ))),
                const PluginPickerLayer(),
                const ExportLayer(),
                ScenesLayer(onClosed: _rootFocus.requestFocus),
                const ShellPanelLayer(),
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
  const _BareKeys({required this.bindings, required this.editing, required this.child});
  final Map<LogicalKeyboardKey, VoidCallback> bindings;

  /// Keys that edit the project, also with modifiers; they repeat when held.
  /// Off in a text field.
  final Map<SingleActivator, VoidCallback> editing;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      final kb = HardwareKeyboard.instance;
      for (final MapEntry(key: keys, value: act) in editing.entries) {
        if (!keys.accepts(event, kb)) continue;
        if (isTypingText) return KeyEventResult.ignored;
        act();
        return KeyEventResult.handled;
      }
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed || kb.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      final cb = bindings[event.logicalKey];
      if (cb == null || isTypingText) return KeyEventResult.ignored;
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
