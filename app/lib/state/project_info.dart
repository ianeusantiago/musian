import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../project/document.dart';
import 'history.dart';
import 'project_state.dart';

/// How a pan becomes two gains. The index is the engine's number.
enum PanLaw {
  circular('Circular'),
  triangular('Triangular');

  const PanLaw(this.label);
  final String label;
}

/// The texts of the Projeto tab; the name is the key in the file.
enum InfoField { title, author, genre, comments }

/// What the user says about the project, and its pan law. Saved in it.
@immutable
class ProjectInfo {
  const ProjectInfo(
      {this.title = '', this.author = '', this.genre = '', this.comments = '', this.panLaw = PanLaw.circular});
  final String title, author, genre, comments;
  final PanLaw panLaw;

  String of(InfoField f) => switch (f) {
        InfoField.title => title,
        InfoField.author => author,
        InfoField.genre => genre,
        InfoField.comments => comments,
      };

  ProjectInfo _with(InfoField f, String v) => ProjectInfo(
        title: f == InfoField.title ? v : title,
        author: f == InfoField.author ? v : author,
        genre: f == InfoField.genre ? v : genre,
        comments: f == InfoField.comments ? v : comments,
        panLaw: panLaw,
      );

  ProjectInfo _law(PanLaw l) =>
      ProjectInfo(title: title, author: author, genre: genre, comments: comments, panLaw: l);

  /// For the file: only what was filled in.
  Map<String, String> get texts => {
        for (final f in InfoField.values)
          if (of(f).isNotEmpty) f.name: of(f),
      };

  @override
  bool operator ==(Object other) =>
      other is ProjectInfo &&
      other.title == title &&
      other.author == author &&
      other.genre == genre &&
      other.comments == comments &&
      other.panLaw == panLaw;

  @override
  int get hashCode => Object.hash(title, author, genre, comments, panLaw);
}

class ProjectInfos extends Notifier<ProjectInfo> {
  History get _history => ref.read(historyProvider.notifier);

  /// The text edit that typing goes on with.
  _TextCommand? _typing;

  @override
  ProjectInfo build() => const ProjectInfo();

  /// Writes [text] into the project at once. Typing on in one field is one
  /// undo step, until [endEdit] or any other step.
  bool edit(InfoField f, String text) {
    if (state.of(f) == text) return true;
    final t = _typing;
    if (t != null && t.field == f && _history.isLast(t) && !ref.read(historyProvider).canRedo) {
      t.to = text;
      _set(f, text);
      _history.amended();
      return true;
    }
    final c = _TextCommand(this, f, state.of(f), text);
    if (!_history.run(c)) return false;
    _typing = c;
    return true;
  }

  void endEdit() => _typing = null;

  bool setPanLaw(PanLaw law) => law != state.panLaw && _history.run(_LawCommand(this, state.panLaw, law));

  void _set(InfoField f, String text) => state = state._with(f, text);

  bool _setLaw(PanLaw l) {
    if (!ref.read(engineProvider).setPanLaw(l.index)) return false;
    state = state._law(l);
    return true;
  }

  // ---- project ----

  void reset() => _apply(const ProjectInfo());

  void loadFrom(ProjectDocument doc) {
    String text(InfoField f) => doc.info[f.name] ?? '';
    _apply(ProjectInfo(
      title: text(InfoField.title),
      author: text(InfoField.author),
      genre: text(InfoField.genre),
      comments: text(InfoField.comments),
      panLaw: PanLaw.values.elementAtOrNull(doc.panLaw) ?? PanLaw.circular,
    ));
  }

  void _apply(ProjectInfo i) {
    _typing = null;
    ref.read(engineProvider).setPanLaw(i.panLaw.index);
    state = i;
  }
}

final projectInfoProvider = NotifierProvider<ProjectInfos, ProjectInfo>(ProjectInfos.new);

class _TextCommand implements EditCommand {
  _TextCommand(this._infos, this.field, this.from, this.to);
  final ProjectInfos _infos;
  final InfoField field;
  final String from;
  String to;

  @override
  bool apply(ProjectState s) {
    _infos._set(field, to);
    return true;
  }

  @override
  void revert(ProjectState s) => _infos._set(field, from);

  @override
  String get label => 'Informações do projeto';
}

class _LawCommand implements EditCommand {
  _LawCommand(this._infos, this.from, this.to);
  final ProjectInfos _infos;
  final PanLaw from, to;

  @override
  bool apply(ProjectState s) => _infos._setLaw(to);

  @override
  void revert(ProjectState s) => _infos._setLaw(from);

  @override
  String get label => 'Lei de pan';
}

/// The project's BPM as one undo step.
class SetBpmCommand implements EditCommand {
  SetBpmCommand(this.from, this.to);
  final double from, to;

  @override
  bool apply(ProjectState s) => s.setBpm(to);

  @override
  void revert(ProjectState s) => s.setBpm(from);

  @override
  String get label => 'BPM do projeto';
}
