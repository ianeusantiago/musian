import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart' show EditOp;
import 'audio_editor.dart';
import 'channel_groups.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'history.dart';
import 'history_labels.dart';
import 'notes.dart';
import 'piano_roll_view.dart';
import 'playlist_view.dart';
import 'project_file.dart';
import 'project_state.dart';

/// What the Editar menu and its keys act on: where the keyboard is.
enum EditTarget { playlist, pianoRoll, channelRack, audioEditor, text, none }

enum EditAction { cut, copy, paste, duplicate, delete, selectAll }

/// [text]: the field, for [EditTarget.text].
typedef EditFocus = ({EditTarget target, EditableTextState? text});

/// Where the keyboard was last, the menu bar not counted (the shell keeps it).
class EditFocusNotifier extends Notifier<EditFocus> {
  @override
  EditFocus build() => (target: EditTarget.playlist, text: null);
  void set(EditFocus f) {
    if (f != state) state = f;
  }
}

final editFocusProvider = NotifierProvider<EditFocusNotifier, EditFocus>(EditFocusNotifier.new);

/// Clips that are in the project already when this is recorded.
class _PasteCommand implements EditCommand, PendingCommand {
  _PasteCommand(List<int> ids) : _remove = DeleteClipsCommand(ids);
  final DeleteClipsCommand _remove;
  bool _in = true;

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    pending = _in ? null : _remove.revert(s);
    _in = true;
    return true;
  }

  @override
  void revert(ProjectState s) {
    _remove.apply(s);
    _in = false;
  }

  @override
  String get label => 'Paste clips';
}

class EditCommands {
  EditCommands(this._ref);
  final Ref _ref;

  /// What "Copiar" took, with the exact start ticks. The clips stand for
  /// patterns and automations of [_from]: another project cannot paste them.
  List<(ClipModel, double at)> _clips = const [];
  int _from = 0, _pastes = 0;
  double _span = 0; // ticks

  History get _history => _ref.read(historyProvider.notifier);
  ProjectState get _project => _ref.read(projectProvider.notifier);
  ChannelRack get _rack => _ref.read(channelRackProvider.notifier);
  ProjectFile get _file => _ref.read(projectFileProvider.notifier);
  AudioEditor get _editor => _ref.read(audioEditorProvider.notifier);
  ChannelModel? get _channel => _ref.read(selectedChannelModelProvider);

  List<int> _selected({bool unlocked = false}) => [
        for (final id in _ref.read(playlistViewProvider).selection)
          if (_project.clipById(id) != null && !(unlocked && _project.clipLocked(id))) id,
      ];

  List<NoteModel> get _notes {
    final sel = _ref.read(pianoRollViewProvider).selection;
    return [for (final n in _channel?.notes ?? const <NoteModel>[]) if (sel.contains(n.id)) n];
  }

  /// Why [a] cannot be done on [f] now, or null when it can.
  String? blocked(EditAction a, EditFocus f) => switch (f.target) {
        EditTarget.text => _textBlocked(a, f.text),
        EditTarget.playlist => switch (a) {
            EditAction.paste => _clips.isEmpty
                ? 'Nenhum clipe copiado'
                : _from != _file.identity
                    ? 'Os clipes copiados são de outro projeto'
                    : null,
            EditAction.selectAll => _project.allClips.isEmpty ? 'A Playlist está vazia' : null,
            _ => _selected().isEmpty
                ? 'Nenhum clipe selecionado'
                : a != EditAction.copy && _selected(unlocked: true).isEmpty
                    ? 'Pista travada: destrave no menu da pista'
                    : null,
          },
        EditTarget.pianoRoll => _channel == null
            ? 'Selecione um canal no Channel Rack'
            : switch (a) {
                EditAction.paste =>
                  _ref.read(noteClipboardProvider).isEmpty ? 'Nenhuma nota copiada' : null,
                EditAction.selectAll => _channel!.notes.isEmpty ? 'O canal não tem notas' : null,
                _ => _notes.isEmpty ? 'Nenhuma nota selecionada' : null,
              },
        EditTarget.channelRack => switch (a) {
            EditAction.selectAll => _ref.read(channelRackProvider).isEmpty ? 'Não há canais' : null,
            EditAction.duplicate => _rack.targets().isEmpty ? 'Nenhum canal selecionado' : null,
            // Not the channel on show, as Alt+Del takes: it was not picked.
            EditAction.delete => _ref.read(rackSelectionProvider).any((id) => _rack.byId(_rack.resolve(id)) != null)
                ? null
                : 'Nenhum canal selecionado',
            _ => 'Canais não são copiados: use Duplicar',
          },
        EditTarget.audioEditor => switch (a) {
            EditAction.selectAll =>
              (_ref.read(audioEditorProvider)?.length ?? 0) == 0 ? 'Nenhum áudio aberto' : null,
            EditAction.delete =>
              _ref.read(audioEditorProvider)?.selection == null ? 'Selecione um trecho do áudio' : null,
            _ => 'O editor de áudio não tem este comando',
          },
        EditTarget.none => 'Clique antes na Playlist, no Piano Roll ou no Channel Rack',
      };

  String? _textBlocked(EditAction a, EditableTextState? t) {
    if (t == null || !t.mounted) return 'O campo de texto foi fechado';
    final v = t.textEditingValue;
    return switch (a) {
      EditAction.paste => null, // what Windows has to paste is known only when asked
      EditAction.selectAll => v.text.isEmpty ? 'O campo está vazio' : null,
      EditAction.duplicate => 'Texto não tem este comando',
      _ => !v.selection.isValid || v.selection.isCollapsed ? 'Nenhum texto selecionado' : null,
    };
  }

  void run(EditAction a, EditFocus f) {
    if (blocked(a, f) != null) return;
    switch (f.target) {
      case EditTarget.text:
        _onText(a, f.text!);
      case EditTarget.playlist:
        _onClips(a);
      case EditTarget.pianoRoll:
        onNotes(a);
      case EditTarget.channelRack:
        switch (a) {
          case EditAction.selectAll:
            _ref.read(rackSelectionProvider.notifier).set({for (final c in _ref.read(channelRackProvider)) c.id});
          case EditAction.duplicate:
            unawaited(_rack.cloneTargets());
          case EditAction.delete:
            _rack.removeTargets();
          default:
        }
      case EditTarget.audioEditor:
        a == EditAction.delete ? _editor.apply(EditOp.delete) : _editor.selectAll();
      case EditTarget.none:
    }
  }

  void _onText(EditAction a, EditableTextState t) {
    const cause = SelectionChangedCause.toolbar;
    switch (a) {
      case EditAction.cut:
        t.cutSelection(cause);
      case EditAction.copy:
        t.copySelection(cause);
      case EditAction.paste:
        unawaited(t.pasteText(cause));
      case EditAction.selectAll:
        t.selectAll(cause);
      case EditAction.delete:
        final v = t.textEditingValue;
        t.userUpdateTextEditingValue(
            TextEditingValue(
              text: v.selection.textBefore(v.text) + v.selection.textAfter(v.text),
              selection: TextSelection.collapsed(offset: v.selection.start),
            ),
            cause);
      case EditAction.duplicate:
    }
  }

  /// On the notes of the selected channel; also the Piano Roll's own keys.
  void onNotes(EditAction a) {
    final ch = _channel;
    if (ch == null) return;
    final view = _ref.read(pianoRollViewProvider.notifier);
    final clipboard = _ref.read(noteClipboardProvider.notifier);
    final sel = _notes, ids = {for (final n in sel) n.id};
    void remove(String label) {
      if (_rack.commitNotes(ch.id, ch.notes, [for (final n in ch.notes) if (!ids.contains(n.id)) n], label: label)) {
        view.clearSelection();
      }
    }

    void add((List<NoteModel>, Set<int>) r, String label) {
      if (r.$2.isNotEmpty && _rack.commitNotes(ch.id, ch.notes, r.$1, label: label)) view.select(r.$2);
    }

    switch (a) {
      case EditAction.selectAll:
        view.select({for (final n in ch.notes) n.id});
      case EditAction.paste:
        add(clipboard.paste(ch.notes), 'Paste notes');
      case _ when sel.isEmpty:
        return;
      case EditAction.cut:
        clipboard.copy(sel, cut: true);
        remove('Cut notes');
      case EditAction.copy:
        clipboard.copy(sel);
      case EditAction.duplicate:
        add(duplicateNotes(ch.notes, ids), 'Duplicate notes');
      case EditAction.delete:
        remove('Delete notes');
    }
  }

  void _onClips(EditAction a) {
    switch (a) {
      case EditAction.selectAll:
        _ref.read(playlistViewProvider.notifier).select({for (final c in _project.allClips) c.info.id});
      case EditAction.copy:
        _copy(_selected());
      case EditAction.cut:
        _copy(_selected(unlocked: true));
        _pastes = -1; // the first paste puts them back where they were
        deleteClips();
      case EditAction.delete:
        deleteClips();
      case EditAction.duplicate:
        duplicateClips();
      case EditAction.paste:
        unawaited(_paste());
    }
  }

  /// The selected clips, but those on locked tracks.
  void deleteClips() {
    final ids = _selected(unlocked: true);
    if (ids.isEmpty) return;
    _history.run(DeleteClipsCommand(ids));
    _ref.read(playlistViewProvider.notifier).clearSelection();
  }

  /// Copies the selected clips to right after their end and selects the copies.
  void duplicateClips() {
    final clips = [for (final id in _selected(unlocked: true)) _project.clipById(id)!];
    if (clips.isEmpty) return;
    final start = clips.map((c) => c.info.startFrame).reduce(math.min);
    final end = clips.map(_project.clipEnd).reduce(math.max);
    final cmd = DuplicateClipsCommand([for (final c in clips) c.info.id], end - start);
    if (_history.run(cmd)) {
      _ref.read(playlistViewProvider.notifier).select(cmd.made(_project).toSet());
    }
  }

  void _copy(List<int> ids) {
    final clips = [for (final id in ids) _project.clipById(id)!];
    _clips = [for (final c in clips) (c, _project.startTick(c))];
    _span = clips.map((c) => _project.tickAt(_project.clipEnd(c))).reduce(math.max) -
        _clips.map((c) => c.$2).reduce(math.min);
    _from = _file.identity;
    _pastes = 0;
  }

  /// Right after what was copied, then after the paste before. One undo step.
  Future<void> _paste() async {
    if (_history.busy && !await _history.settled()) return;
    if (_from != _file.identity) return;
    // A cut that was undone left them there: as after a copy.
    if (_pastes < 0 && _clips.any((c) => _project.clipById(_project.resolve(c.$1.info.id)) != null)) _pastes = 0;
    final clips = _clips, shift = _span * ++_pastes, project = _project.generation;
    final made = <int>[];
    var lost = false;
    try {
      for (final (c, at) in clips) {
        if (_project.trackById(c.info.trackId)?.locked ?? true) {
          lost = true;
          continue;
        }
        final to = at + shift, t = c.ticks;
        final id = await _project.restoreClip(
            t != null
                ? c.copyWith(ticks: (start: to.round(), length: t.length, offset: t.offset))
                : c.copyWith(info: c.info.copyWith(startFrame: _project.frameAt(to)), at: null),
            c.info.trackId,
            at: to);
        id > 0 ? made.add(id) : lost = true;
      }
    } on LoadAbandoned {
      lost = true; // or a stuck undo was given up: what is in needs its step
    }
    if (project != _project.generation) return; // the project was replaced
    if (lost) _ref.read(hintProvider.notifier).show('Alguns clipes não puderam ser colados');
    if (made.isEmpty) return;
    if (await _history.runLater(_PasteCommand(made))) {
      _ref.read(playlistViewProvider.notifier).select(made.toSet());
    }
  }

  /// Undo ([redo] false) or redo on [f]: its name and why it cannot be done.
  (String, String?) stepOf(EditFocus f, {required bool redo}) {
    final name = redo ? 'Refazer' : 'Desfazer', none = 'Nada para ${name.toLowerCase()}';
    switch (f.target) {
      case EditTarget.text:
        return (name, (f.text?.mounted ?? false) ? null : 'O campo de texto foi fechado');
      case EditTarget.audioEditor:
        final m = _ref.read(audioEditorProvider);
        return (name, ((redo ? m?.canRedo : m?.canUndo) ?? false) ? null : none);
      default:
        final l = _history.labels, d = _history.depth;
        if (redo ? d >= l.length : d == 0) return (name, none);
        return ('$name: ${historyLabel(l[redo ? d : d - 1])}', null);
    }
  }

  void step(EditFocus f, {required bool redo}) {
    switch (f.target) {
      case EditTarget.text:
        // The field's own undo is below its focus node.
        if (f.text?.widget.focusNode.context case final ctx?) {
          const cause = SelectionChangedCause.toolbar;
          redo
              ? Actions.maybeInvoke(ctx, const RedoTextIntent(cause))
              : Actions.maybeInvoke(ctx, const UndoTextIntent(cause));
        }
      case EditTarget.audioEditor:
        redo ? _editor.redo() : _editor.undo();
      default:
        unawaited(redo ? _history.redo() : _history.undo());
    }
  }
}

final editCommandsProvider = Provider<EditCommands>(EditCommands.new);
