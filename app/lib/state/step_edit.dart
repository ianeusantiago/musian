import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../ui/browser/plugin_picker.dart';
import '../ui/piano_roll/tool_dialogs.dart';
import '../ui/shell/shell_panel.dart';
import '../ui/windows/window_manager.dart';
import 'autosave.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'history.dart';
import 'midi_input.dart';
import 'note_recording.dart';
import 'notes.dart';
import 'patterns.dart';
import 'piano_roll_view.dart';
import 'project_state.dart';
import 'visuals.dart';

@immutable
class StepEditState {
  const StepEditState({this.on = false, this.tick = 0});
  final bool on;

  /// Where the next note goes, in the current pattern.
  final int tick;
}

/// Step edit (Ctrl+E in the Piano Roll): with the song stopped, each key or
/// chord played is written at the cursor, which then moves one snap.
class StepEdit extends Notifier<StepEditState> {
  final _held = <int>{};
  final _chord = <MidiEvent>[];

  @override
  StepEditState build() {
    final inputs = ref.read(midiInputsProvider.notifier)..addListener(_event);
    ref.onDispose(() => inputs.removeListener(_event));
    return const StepEditState();
  }

  Patterns get _pats => ref.read(patternsProvider.notifier);
  int get _snap {
    final s = ref.read(pianoRollViewProvider).snap.ticks;
    return s > 1 ? s : kStepTicks;
  }

  int get _end => _pats.model.currentPattern.length * kStepTicks;

  void toggle() => _set(!state.on);

  /// The Piano Roll was closed.
  void off() {
    if (ref.mounted && state.on) _set(false);
  }

  void _set(bool on) {
    _held.clear();
    _chord.clear();
    ref.read(midiInputsProvider.notifier).keepPolling(this, on);
    state = StepEditState(on: on, tick: state.tick < _end ? state.tick : 0);
    ref.read(hintProvider.notifier).show(on
        ? 'Passo a passo ligado: toque uma nota ou um acorde; ← e → movem o cursor'
        : 'Passo a passo desligado');
  }

  /// Moves the cursor to the snap cell of [tick].
  void moveTo(int tick) => state = StepEditState(on: state.on, tick: tick.clamp(0, _end - 1) ~/ _snap * _snap);

  /// One snap on (or back), around the ends of the pattern.
  void move(int by) {
    final next = state.tick + by * _snap;
    if (next < 0) return moveTo(_end - 1);
    state = StepEditState(on: state.on, tick: next >= _end ? 0 : next);
  }

  /// Something lies over the Piano Roll: a note would be written unseen.
  bool get _covered {
    if (ref.read(windowManagerProvider).any((w) => w.kind == WindowKind.export) ||
        ref.read(scenesProvider) != null ||
        ref.read(shellPanelProvider) != null ||
        ref.read(pluginPickerProvider) ||
        ref.read(noteToolDialogProvider) != null ||
        ref.read(autosaveProvider).offers.isNotEmpty) {
      return true;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus != null && !(ModalRoute.of(focus)?.isFirst ?? true); // a dialog
  }

  void _event(MidiEvent e) {
    if (!state.on) return;
    if (_covered) {
      _held.clear();
      _chord.clear();
      return;
    }
    switch (e.type) {
      case MidiEventType.noteOn when !ref.read(projectProvider).isPlaying && e.channel != 0:
        _held.add(e.note);
        _chord.add(e);
      case MidiEventType.noteOff:
        if (_held.remove(e.note) && _held.isEmpty) _write();
      case MidiEventType.lost:
        _held.clear();
        _write();
      default:
    }
  }

  void _write() {
    final rack = ref.read(channelRackProvider.notifier);
    final p = _pats.model.currentPattern;
    final add = <int, List<NoteModel>>{};
    final at = state.tick < _end ? state.tick : 0;
    for (final e in _chord) {
      final ch = rack.resolve(e.channel);
      if (rack.byId(ch) == null) continue;
      (add[ch] ??= []).add(NoteModel(
          id: newNoteId(), start: at, length: _snap, pitch: e.data, velocity: e.value.clamp(0.0, 1.0)));
    }
    _chord.clear();
    if (add.isEmpty) return;
    final ok = ref.read(historyProvider.notifier).run(CompoundCommand('Passo a passo', [
          for (final e in add.entries)
            rack.notesCommand(p.id, e.key, p.dataFor(e.key).notes, mergeNotes(p.dataFor(e.key).notes, e.value)),
        ]));
    if (ok) move(1);
  }
}

final stepEditProvider = NotifierProvider<StepEdit, StepEditState>(StepEdit.new);
