import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../project/document.dart';
import '../project/musian_file.dart';
import '../project/sample_cache.dart';
import '../theme/settings.dart';
import 'audio_editor.dart';
import 'automation.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'last_touched.dart';
import 'markers.dart';
import 'history.dart';
import 'mixer.dart';
import 'mixer_view.dart';
import 'patterns.dart';
import 'project_info.dart';
import 'project_state.dart';
import 'recording.dart';
import 'save_dialog.dart';

const kProjectExt = 'musian';
const kUntitled = 'Sem título';
const _kLongHint = Duration(seconds: 10);
const _kSaveFailed = 'Não foi possível salvar o projeto';
const kProjectBusy = 'Aguarde: o projeto ainda está sendo salvo ou aberto';

/// Save dialog; returns the chosen path or null if cancelled.
typedef ProjectSavePicker = Future<String?> Function(String suggestedName);

/// Open dialog filtered to `.musian`; returns the path or null.
typedef ProjectOpenPicker = Future<String?> Function();

final projectSavePickerProvider = Provider<ProjectSavePicker>((ref) => (name) =>
    ref.read(saveDialogProvider)(title: 'Salvar projeto', fileName: name, ext: kProjectExt));

final projectOpenPickerProvider = Provider<ProjectOpenPicker>((ref) => () async {
      final f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const [kProjectExt],
        dialogTitle: 'Abrir projeto',
        initialDirectory: existingFolder(ref.read(settingsProvider).projectsFolder),
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      return f?.path;
    });

/// Where opened projects extract their samples.
final projectCacheRootProvider = Provider<Future<Directory> Function()>((ref) => () async =>
    Directory('${(await getApplicationCacheDirectory()).path}${Platform.pathSeparator}projects'));

const _windowChannel = MethodChannel('musian/window');

/// Sets the native window title (runner channel `musian/window`).
final windowTitleProvider = Provider<void Function(String)>((ref) => (title) {
      _windowChannel.invokeMethod<void>('setTitle', title).catchError((_) {});
    });

class ProjectFileState {
  const ProjectFileState({this.path, this.label, this.dirty = false, this.busy = false});
  final String? path;

  /// Name shown while there is no [path] (a recovered copy).
  final String? label;
  final bool dirty;

  /// A save/open is running.
  final bool busy;

  String get name {
    final p = path;
    if (p == null) return label ?? kUntitled;
    final file = p.split(RegExp(r'[\\/]')).last;
    return file.toLowerCase().endsWith('.$kProjectExt')
        ? file.substring(0, file.length - kProjectExt.length - 1)
        : file;
  }

  String get title => '${dirty ? '• ' : ''}Musian — $name';

  ProjectFileState copyWith({String? path, bool? dirty, bool? busy}) => ProjectFileState(
      path: path ?? this.path, label: label, dirty: dirty ?? this.dirty, busy: busy ?? this.busy);
}

/// `Noite.musian` → `Noite_2.musian`, `Noite_2` → `Noite_3`; the first that
/// is higher than every version there.
String nextVersionPath(String path) {
  final dot = path.toLowerCase().endsWith('.$kProjectExt') ? path.length - kProjectExt.length - 1 : path.length;
  final m = RegExp(r'^(.*)_(\d{1,9})$', dotAll: true).firstMatch(path.substring(0, dot));
  final base = m?.group(1) ?? path.substring(0, dot);
  var top = m == null ? 1 : int.parse(m.group(2)!);
  final version = RegExp('^${RegExp.escape(p.basename(base))}_(\\d{1,9})\\.$kProjectExt\$',
      caseSensitive: false, dotAll: true);
  try {
    for (final f in Directory(p.dirname(path)).listSync(followLinks: false)) {
      if (version.firstMatch(p.basename(f.path)) case final v?) top = math.max(top, int.parse(v.group(1)!));
    }
  } on FileSystemException {
    // Saving says what is wrong with the folder.
  }
  for (var n = top + 1;; n++) {
    final next = '${base}_$n.$kProjectExt';
    if (FileSystemEntity.typeSync(next) == FileSystemEntityType.notFound) return next;
  }
}

/// [nextVersionPath], made at once as an empty file: another window saving at
/// the same moment takes the next number.
String claimNextVersion(String path) {
  while (true) {
    final next = nextVersionPath(path);
    try {
      File(next).createSync(exclusive: true);
      return next;
    } on FileSystemException {
      if (FileSystemEntity.typeSync(next) == FileSystemEntityType.notFound) return next; // cannot write there
    }
  }
}

const kNewerProjectHint =
    'Este projeto foi salvo por uma versão mais nova do Musian e não pode ser aberto nesta';

/// Current project file: path, dirty flag, Save/Open/New. "Dirty" is any
/// history step (undo included, like FL) or settings change since the last
/// save/open; changes made while loading are not counted.
class ProjectFile extends Notifier<ProjectFileState> {
  bool _quiet = false;

  /// Copies of the session's samples, for when a source file disappears.
  final _sources = SampleSources();

  /// The missing sample that [path] stands in for; null when it is a real one.
  String? originalOf(String path) => _sources.originalOf(path);

  /// The folders its samples were extracted to.
  Set<String> get sampleFolders => _cache.folders;
  final _cache = SampleCache();

  /// Changes when another project (new, opened) takes this one's place.
  int get identity => _identity;
  int _identity = 0;

  /// Goes up with every edit: tells whether an answer about unsaved changes
  /// still covers the project as it is.
  int get edits => _edits;
  int _edits = 0;

  @override
  ProjectFileState build() {
    ref.onDispose(_cache.release);
    void mark() {
      if (_quiet) return;
      _edits++;
      if (!state.dirty) state = state.copyWith(dirty: true);
    }

    ref.listen(historyProvider.select((h) => h.revision), (_, _) => mark());
    ref.listen(channelRackProvider, (_, _) => mark());
    ref.listen(mixerProvider, (_, _) => mark());
    ref.listen(mixerViewProvider, (_, _) => mark());
    ref.listen(recordingProvider.select((r) => r.inputs), (_, _) => mark());
    listenSelf((prev, next) {
      if (prev?.path != next.path) ref.read(recordingProvider.notifier).setProjectPath(next.path);
    });
    ref.listen(patternsProvider, (_, _) => mark());
    ref.listen(settingsProvider.select((s) => s.stretchSamplesToBpm), (_, _) => mark());
    ref.listen(projectProvider.select(_projectKey), (_, _) => mark());
    return const ProjectFileState();
  }

  /// What counts as a project edit outside history (transport position,
  /// playing and stretch swaps do not).
  static String _projectKey(ProjectModel p) => [
        p.bpm, p.swing, p.patternLength, p.songMode, p.metronome, p.masterVolume,
        for (final t in p.tracks) '${t.id}|${t.name}|${t.volume}|${t.mute}|${t.solo}|${t.insert}|${t.clips.length}',
      ].join(';');

  HintNotifier get _hint => ref.read(hintProvider.notifier);

  Future<T> _silently<T>(Future<T> Function() f) async {
    _quiet = true;
    try {
      return await f();
    } finally {
      _quiet = false;
    }
  }

  void _resetAll() {
    ref.read(lastTouchedProvider.notifier).clear();
    ref.read(historyProvider.notifier).abandon(); // before what it loads for goes
    ref.read(audioEditorProvider.notifier).closeNow();
    ref.read(recordingProvider.notifier).abandonPass();
    ref.read(automationsProvider.notifier).reset();
    ref.read(markersProvider.notifier).reset();
    ref.read(projectInfoProvider.notifier).reset();
    ref.read(projectProvider.notifier).reset();
    ref.read(channelRackProvider.notifier).reset();
    ref.read(mixerProvider.notifier).reset();
    ref.read(mixerViewProvider.notifier).reset();
    ref.read(recordingProvider.notifier).reset();
    ref.read(historyProvider.notifier).reset();
  }

  /// Empty project (callers ask about unsaved changes first).
  Future<void> newProject() => _silently(() async {
        _identity++;
        _resetAll();
        state = const ProjectFileState();
      });

  /// Opens [path]. On any read/parse failure the current project is kept and
  /// a hint explains; returns false.
  Future<bool> open(String path) async {
    if (!await _open(path, ProjectFileState(path: path))) return false;
    ref.read(settingsProvider.notifier).addRecentProject(path);
    return true;
  }

  /// Opens [path] as a project without a file (template, recovered copy):
  /// saving asks where, and [path] is never written.
  Future<bool> openCopy(String path, {String? label, bool dirty = false}) =>
      _open(path, ProjectFileState(label: label, dirty: dirty));

  Future<bool> _open(String path, ProjectFileState opened) async {
    if (_history.busy && !await _history.settled()) return false;
    if (state.busy) {
      _hint.show(kProjectBusy);
      return false;
    }
    state = state.copyWith(busy: true);
    final edits = _edits;
    final LoadedProject loaded;
    try {
      final root = await ref.read(projectCacheRootProvider)();
      loaded = await readMusianFile(path, cacheRoot: root, cache: _cache);
    } on UnsupportedProjectVersion {
      _hint.show(kNewerProjectHint, duration: _kLongHint);
      state = state.copyWith(busy: false);
      return false;
    } catch (_) {
      _hint.show('Não foi possível abrir este projeto');
      state = state.copyWith(busy: false);
      return false;
    }
    // Cheap pre-check (no engine): every sample exists with an audio header,
    // so the common failure never resets the current project.
    final bad = [
      for (final f in loaded.samplePaths.values)
        if (!looksLikeAudio(f)) f.split(RegExp(r'[\\/]')).last,
    ];
    if (bad.isNotEmpty) {
      _hint.show('Não foi possível abrir este projeto (sample inválido: ${bad.join(', ')})');
      state = state.copyWith(busy: false);
      return false;
    }
    if (_edits != edits || _history.busy || ref.read(recordingProvider.notifier).unplaced) {
      _hint.show('O projeto mudou enquanto o outro era aberto: nada foi aberto');
      state = state.copyWith(busy: false);
      return false;
    }
    // Snapshot to roll back to: source paths double as sample paths.
    final before = state;
    final snapshot = captureDocument(ref);
    try {
      final failed = await _silently(() => _replay(loaded.doc, loaded.samplePaths));
      if (failed.isNotEmpty) throw StateError('samples failed: ${failed.join(', ')}');
    } catch (_) {
      var note = '';
      try {
        final lost = await _silently(() => _replay(snapshot, snapshot.samples));
        if (lost.isNotEmpty) note = ' (não restaurados: ${lost.toSet().join(', ')})';
      } catch (_) {
        note = ' (o projeto anterior não pôde ser restaurado por completo)';
      }
      state = before.copyWith(busy: false);
      _hint.show('Não foi possível abrir este projeto$note');
      return false;
    }
    _identity++;
    _sources.opened(path, loaded);
    state = opened;
    if (loaded.placeholders.isNotEmpty) {
      final names = {for (final p in loaded.placeholders.values) p.split(RegExp(r'[\\/]')).last};
      _hint.show('Amostras não encontradas: ${names.join(', ')} (canais e clipes mantidos)',
          duration: _kLongHint);
    }
    return true;
  }

  @visibleForTesting
  Future<List<String>> replayForTest(ProjectDocument doc, Map<String, String> samples) =>
      _replay(doc, samples);

  /// Resets everything and replays [doc]; returns samples that failed to load.
  Future<List<String>> _replay(ProjectDocument doc, Map<String, String> samples) async {
    _resetAll();
    ref.read(settingsProvider.notifier).setStretchSamplesToBpm(doc.stretch);
    final f = [
      ...await ref.read(projectProvider.notifier).loadFrom(doc, samples),
      ...await ref.read(channelRackProvider.notifier).loadFrom(doc, samples),
    ];
    ref.read(mixerProvider.notifier).loadFrom(doc);
    ref.read(mixerViewProvider.notifier).loadFrom(doc);
    ref.read(recordingProvider.notifier).loadFrom(doc);
    ref.read(automationsProvider.notifier)
        .loadFrom(doc, ref.read(channelRackProvider.notifier).loadedIds);
    ref.read(projectProvider.notifier).loadPatternClips(doc);
    ref.read(markersProvider.notifier).loadFrom(doc);
    ref.read(projectInfoProvider.notifier).loadFrom(doc);
    return f;
  }

  /// While an undo or redo is loading the project is half-way: it is waited
  /// for, and one left incomplete (the user was told) stops what needed it.
  History get _history => ref.read(historyProvider.notifier);

  /// Saves to the current path, or asks for one; false if cancelled/failed.
  Future<bool> save() async {
    if (_history.busy && !await _history.settled()) return false;
    final path = state.path;
    if (path == null) return saveAs();
    final doc = _capture();
    return doc != null && await _saveTo(path, doc);
  }

  /// Saves beside the current file as its next version ([nextVersionPath]),
  /// which becomes the current one. Without a file it asks where.
  Future<bool> saveNewVersion() async {
    if (_history.busy && !await _history.settled()) return false;
    final path = state.path;
    if (path == null) return saveAs();
    final doc = _capture();
    if (doc == null) return false;
    final next = claimNextVersion(path);
    if (await _saveTo(next, doc)) return true;
    try {
      final f = File(next);
      if (f.existsSync() && f.lengthSync() == 0) f.deleteSync();
    } on FileSystemException {
      // An empty file more.
    }
    return false;
  }

  /// Asks where and saves the project as it was when the dialog opened.
  Future<bool> saveAs() async {
    if (_history.busy && !await _history.settled()) return false;
    final doc = _capture();
    if (doc == null) return false;
    final String? picked;
    try {
      picked = await ref.read(saveGateProvider).pick(
          () => _identity, () => ref.read(projectSavePickerProvider)('${state.name}.$kProjectExt'));
    } catch (_) {
      _hint.show(_kSaveFailed);
      return false;
    }
    if (picked == null) return false;
    final path = withExtension(picked, kProjectExt);
    if (path == null) {
      _hint.show(fileExistsHint(picked, kProjectExt));
      return false;
    }
    return _saveTo(path, doc);
  }

  /// The project now; null, with a message, when it cannot be saved. While
  /// another one is opening it is half of each.
  ProjectDocument? _capture() {
    if (state.busy) {
      _hint.show(kProjectBusy);
      return null;
    }
    try {
      return captureDocument(ref);
    } catch (_) {
      _hint.show(_kSaveFailed);
      return null;
    }
  }

  Future<bool> _saveTo(String path, ProjectDocument doc) =>
      ref.read(saveGateProvider).track(_write(path, doc));

  Future<bool> _write(String path, ProjectDocument doc) async {
    if (state.busy) {
      _hint.show(kProjectBusy);
      return false;
    }
    state = state.copyWith(busy: true);
    final id = _identity;
    try {
      final r = await writeDocument(path, doc);
      // Edits made while writing are not in the file: they keep it dirty. A
      // new project started meanwhile is not the one in the file.
      if (id == _identity) state = ProjectFileState(path: path, dirty: _changedSince(doc));
      ref.read(settingsProvider.notifier).addRecentProject(path);
      if (r.missing.isEmpty) {
        _hint.show('Projeto salvo');
      } else {
        final bak = r.backup?.split(RegExp(r'[\\/]')).last;
        _hint.show(
            'Projeto salvo. Amostras não encontradas: ${r.missing.join(', ')}'
            '${bak == null ? '' : '. Versão anterior em $bak'}',
            duration: _kLongHint);
      }
      return true;
    } catch (_) {
      if (id == _identity) state = state.copyWith(busy: false);
      _hint.show(_kSaveFailed);
      return false;
    }
  }

  /// Writes [doc] with the missing-sample rules of [writeMusianFile]; does not
  /// change which file is open.
  Future<SaveResult> writeDocument(String path, ProjectDocument doc) =>
      writeMusianFile(path, doc, sources: _sources);

  bool _changedSince(ProjectDocument saved) =>
      captureDocument(ref).toJson().toString() != saved.toJson().toString();
}

final projectFileProvider =
    NotifierProvider<ProjectFile, ProjectFileState>(ProjectFile.new);
