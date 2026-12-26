import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../project/safe_file.dart';
import '../theme/settings.dart';
import 'app_settings.dart';
import 'autosave.dart';
import 'browser.dart' show ProjectPlace, musianFoldersProvider;
import 'hint.dart';
import 'project_file.dart';
import 'project_state.dart';
import 'templates.dart';

const kLateSettingsHint =
    'As configurações demoraram a carregar: a saída de áudio escolhida só vale ao abrir o Musian de novo';

/// Reads the settings. A data folder that does not answer in [limit] must not
/// hold the window back: they are taken over when they come.
Future<void> loadSettings(ProviderContainer c, {Duration limit = const Duration(seconds: 2)}) {
  final loading = c.read(appSettingsProvider.notifier).load();
  return loading.timeout(limit, onTimeout: () {
    final used = c.read(settingsProvider);
    loading.then((_) {
      final s = c.read(settingsProvider);
      if (s.output == used.output && s.sampleRate == used.sampleRate) return;
      c.read(hintProvider.notifier).show(kLateSettingsHint, duration: const Duration(seconds: 10));
    });
  });
}

/// Creates the engine with the saved output and rate.
Future<void> startEngine(ProviderContainer c) {
  final s = c.read(settingsProvider);
  return c.read(engineProvider).init(sampleRate: s.sampleRate, output: s.output);
}

/// Shift is down now. Asked to Windows: a key pressed before there was a window
/// is unknown to Flutter.
bool shiftHeld() {
  const shift = 0x10;
  return DynamicLibrary.open('user32.dll')
          .lookupFunction<Int16 Function(Int32), int Function(int)>('GetAsyncKeyState')(shift) <
      0;
}

/// A file saying which project is being opened by itself, there until it is
/// open and has sounded for some seconds. One left by a process that is gone
/// means that the project took it down.
class StartMark {
  StartMark(this._ref) {
    _ref.onDispose(_letGo);
  }
  final Ref _ref;
  static const _prefix = 'abrindo';
  static const _trust = 5; // seconds

  /// Held locked while this process lives.
  RandomAccessFile? _file;
  Timer? _timer;

  Future<Directory> get _dir => _ref.read(appDataRootProvider)();

  /// The projects of the marks left behind, which go away.
  Future<List<String>> takeLeft() async {
    final out = <String>[];
    try {
      final dir = await _dir;
      if (!await dir.exists()) return out;
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || !p.basename(f.path).startsWith('$_prefix-')) continue;
        final lock = tryLockFile(f.path);
        if (lock == null) continue; // another window, at work
        releaseLock(lock);
        final text = utf8.decode(await f.readAsBytes(), allowMalformed: true);
        await f.delete();
        out.add(text.startsWith('$_prefix ') ? text.substring(_prefix.length + 1) : '');
      }
    } on FileSystemException {
      // Whatever was read counts.
    }
    return out;
  }

  Future<void> set(String path) async {
    clear();
    RandomAccessFile? f;
    try {
      final dir = await _dir;
      await dir.create(recursive: true);
      f = File(p.join(dir.path, '$_prefix-$pid-${DateTime.now().microsecondsSinceEpoch}.txt'))
          .openSync(mode: FileMode.write);
      f
        ..lockSync(FileLock.exclusive)
        ..writeStringSync('$_prefix $path')
        ..flushSync();
      _file = f;
    } on FileSystemException {
      f?.closeSync(); // no mark: it opens as before
    }
  }

  /// The project is open: takes the mark away once the interface and the audio
  /// have worked for [_trust] seconds. Without an output there is no audio to
  /// wait for.
  void opened() {
    if (_file == null) return;
    final engine = _ref.read(engineProvider), sounding = engine.deviceHealthy;
    var good = 0;
    _timer = _ref.read(autosaveTimerProvider)(const Duration(seconds: 1), (_) {
      good = !sounding || engine.deviceHealthy ? good + 1 : 0;
      if (good >= _trust) clear();
    });
  }

  /// Also when the window closes: that is no crash.
  void clear() {
    final f = _file;
    _letGo();
    if (f == null) return;
    try {
      File(f.path).deleteSync();
    } on FileSystemException {
      // The next start is an empty one.
    }
  }

  void _letGo() {
    _timer?.cancel();
    if (_file case final f?) releaseLock(f);
    _file = null;
  }
}

final startMarkProvider = Provider<StartMark>(StartMark.new);

/// Opens what the user wants to begin with, unless there is work to recover
/// or something was already done. The templates and the crashed sessions must
/// have been looked for.
///
/// [empty]: the user asked to begin with nothing this time (Shift held).
Future<void> openStartProject(ProviderContainer c, {bool empty = false}) async {
  final s = c.read(settingsProvider);
  final file = c.read(projectFileProvider.notifier);
  bool untouched() {
    final f = c.read(projectFileProvider);
    return !f.dirty && !f.busy && f.path == null && file.edits == 0 && file.identity == 0;
  }

  if (s.startWith == StartWith.empty || !untouched() || c.read(autosaveProvider).offers.isNotEmpty) return;
  final hint = c.read(hintProvider.notifier);
  if (empty) {
    hint.show('Shift: começando com um projeto vazio');
    return;
  }
  if (s.startWith == StartWith.last) {
    final mark = c.read(startMarkProvider);
    if (await mark.takeLeft() case final left when left.isNotEmpty) {
      final path = left.last;
      if (path.isNotEmpty && !s.recentProjects.any((r) => r.toLowerCase() == path.toLowerCase())) {
        c.read(settingsProvider.notifier).addRecentProject(path);
      }
      hint.show(
          'O Musian fechou ao abrir "${p.basename(path)}": começando vazio. O projeto está em Arquivo, nos recentes',
          duration: const Duration(seconds: 20));
      return;
    }
    final path = s.recentProjects.firstOrNull;
    if (path == null) return;
    if (!await File(path).exists()) {
      hint.show('O último projeto não foi encontrado');
      return;
    }
    // A template or automatic copy never opens as the file it is in.
    if (await c.read(musianFoldersProvider.notifier).placeOf(path) != ProjectPlace.project) return;
    if (!untouched()) return;
    await mark.set(path);
    await file.open(path) ? mark.opened() : mark.clear();
    return;
  }
  final t = c.read(templatesProvider).where((t) => t.name == s.startTemplate).firstOrNull;
  if (t == null) {
    hint.show('O modelo "${s.startTemplate}" não foi encontrado');
    return;
  }
  await c.read(templatesProvider.notifier).open(t);
}
