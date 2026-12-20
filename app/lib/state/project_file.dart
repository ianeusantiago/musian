import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../project/document.dart';
import '../project/musian_file.dart';
import '../theme/settings.dart';
import 'audio_editor.dart';
import 'automation.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'markers.dart';
import 'history.dart';
import 'mixer.dart';
import 'patterns.dart';
import 'project_state.dart';
import 'recording.dart';

const kProjectExt = 'musian';
const kUntitled = 'Sem título';

/// Save dialog; returns the chosen path or null if cancelled.
typedef ProjectSavePicker = Future<String?> Function(String suggestedName);

/// Open dialog filtered to `.musian`; returns the path or null.
typedef ProjectOpenPicker = Future<String?> Function();

final projectSavePickerProvider = Provider<ProjectSavePicker>((ref) => (name) async {
      // The plugin writes [bytes] itself; the real file is renamed over it.
      final uri = await FilePicker.saveFile(
        fileName: name,
        bytes: Uint8List(0),
        dialogTitle: 'Salvar projeto',
        windowsOptions: const WindowsOptions(saveExtensions: [kProjectExt]),
      );
      return uri?.toFilePath(windows: Platform.isWindows);
    });

final projectOpenPickerProvider = Provider<ProjectOpenPicker>((ref) => () async {
      final f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const [kProjectExt],
        dialogTitle: 'Abrir projeto',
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
  const ProjectFileState({this.path, this.dirty = false, this.busy = false});
  final String? path;
  final bool dirty;

  /// A save/open is running.
  final bool busy;

  String get name {
    final p = path;
    if (p == null) return kUntitled;
    final file = p.split(RegExp(r'[\\/]')).last;
    return file.toLowerCase().endsWith('.$kProjectExt')
        ? file.substring(0, file.length - kProjectExt.length - 1)
        : file;
  }

  String get title => '${dirty ? '• ' : ''}Musian — $name';

  ProjectFileState copyWith({String? path, bool? dirty, bool? busy}) => ProjectFileState(
      path: path ?? this.path, dirty: dirty ?? this.dirty, busy: busy ?? this.busy);
}

/// Current project file: path, dirty flag, Save/Open/New. "Dirty" is any
/// history step (undo included, like FL) or settings change since the last
/// save/open; changes made while loading are not counted.
class ProjectFile extends Notifier<ProjectFileState> {
  bool _quiet = false;

  @override
  ProjectFileState build() {
    void mark() {
      if (!_quiet && !state.dirty) state = state.copyWith(dirty: true);
    }

    ref.listen(historyProvider.select((h) => h.revision), (_, _) => mark());
    ref.listen(channelRackProvider, (_, _) => mark());
    ref.listen(mixerProvider, (_, _) => mark());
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
    ref.read(audioEditorProvider.notifier).closeNow();
    ref.read(recordingProvider.notifier).abandonPass();
    ref.read(automationsProvider.notifier).reset();
    ref.read(markersProvider.notifier).reset();
    ref.read(projectProvider.notifier).reset();
    ref.read(channelRackProvider.notifier).reset();
    ref.read(mixerProvider.notifier).reset();
    ref.read(recordingProvider.notifier).reset();
    ref.read(historyProvider.notifier).reset();
  }

  /// Empty project (callers ask about unsaved changes first).
  Future<void> newProject() => _silently(() async {
        _resetAll();
        state = const ProjectFileState();
      });

  /// Opens [path]. On any read/parse failure the current project is kept and
  /// a hint explains; returns false.
  Future<bool> open(String path) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true);
    final LoadedProject loaded;
    try {
      final root = await ref.read(projectCacheRootProvider)();
      loaded = await readMusianFile(path, cacheRoot: root);
    } on UnsupportedProjectVersion {
      _hint.show('Arquivo de uma versão mais nova do Musian');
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
    state = ProjectFileState(path: path);
    ref.read(settingsProvider.notifier).addRecentProject(path);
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
    ref.read(recordingProvider.notifier).loadFrom(doc);
    ref.read(automationsProvider.notifier)
        .loadFrom(doc, ref.read(channelRackProvider.notifier).loadedIds);
    ref.read(projectProvider.notifier).loadPatternClips(doc);
    ref.read(markersProvider.notifier).loadFrom(doc);
    return f;
  }

  /// Saves to the current path, or asks for one; false if cancelled/failed.
  Future<bool> save() async {
    final path = state.path;
    return path == null ? saveAs() : _saveTo(path);
  }

  Future<bool> saveAs() async {
    final picked = await ref.read(projectSavePickerProvider)('${state.name}.$kProjectExt');
    if (picked == null) return false;
    final path = picked.toLowerCase().endsWith('.$kProjectExt') ? picked : '$picked.$kProjectExt';
    return _saveTo(path);
  }

  Future<bool> _saveTo(String path) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true);
    final doc = captureDocument(ref);
    try {
      final r = await writeMusianFile(path, doc);
      // Edits made while writing are not in the file: they keep it dirty.
      state = ProjectFileState(path: path, dirty: _changedSince(doc));
      ref.read(settingsProvider.notifier).addRecentProject(path);
      _hint.show(r.missing.isEmpty
          ? 'Projeto salvo'
          : 'Salvo sem: ${r.missing.join(', ')} (arquivos não encontrados)');
      return true;
    } catch (_) {
      state = state.copyWith(busy: false);
      _hint.show('Não foi possível salvar o projeto');
      return false;
    }
  }

  bool _changedSince(ProjectDocument saved) =>
      captureDocument(ref).toJson().toString() != saved.toJson().toString();
}

/// True when [path] exists and starts like WAV/RF64, FLAC or MP3 (ID3 or an
/// MPEG frame sync).
bool looksLikeAudio(String path) {
  final List<int> h;
  try {
    final f = File(path).openSync();
    try {
      h = f.readSync(4096);
    } finally {
      f.closeSync();
    }
  } on FileSystemException {
    return false;
  }
  String tag(int at) => String.fromCharCodes(h.sublist(at, at + 4));
  if (h.length >= 12 && (tag(0) == 'RIFF' || tag(0) == 'RIFX' || tag(0) == 'RF64') && tag(8) == 'WAVE') return true;
  if (h.length >= 4 && (tag(0) == 'fLaC' || tag(0) == 'riff')) return true; // FLAC, Wave64
  if (h.length >= 3 && String.fromCharCodes(h.sublist(0, 3)) == 'ID3') return true;
  for (var i = 0; i + 1 < h.length; i++) {
    if (h[i] == 0xFF && (h[i + 1] & 0xE0) == 0xE0) return true; // MP3 frame sync after padding
  }
  return false;
}

final projectFileProvider =
    NotifierProvider<ProjectFile, ProjectFileState>(ProjectFile.new);
