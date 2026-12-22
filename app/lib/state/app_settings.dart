import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../project/safe_file.dart';
import 'autosave.dart';
import 'hint.dart';

const kSettingsVersion = 1;
const kSettingsFile = 'settings.json';

/// Copy of a damaged [kSettingsFile], kept when it is written again.
const kDamagedSettingsFile = 'settings.danificado.json';
const kSettingsNotSavedHint = 'Não foi possível salvar as configurações do Musian';

/// What outlives a project: values by section and key, as JSON holds them.
class AppSettings {
  const AppSettings([this.sections = const {}]);
  final Map<String, Map<String, Object?>> sections;

  /// [fallback] when absent or of another type.
  T get<T>(String section, String key, T fallback) {
    final v = sections[section]?[key];
    if (v is T && v != null) return v;
    if (fallback is double && v is num && v.isFinite) return v.toDouble() as T;
    return fallback;
  }

  List<String> strings(String section, String key) => switch (sections[section]?[key]) {
        final List<Object?> l => [for (final x in l) if (x is String) x],
        _ => const [],
      };
}

enum _Found { none, good, damaged, unusable }

/// One JSON file in the app's data folder. Only the keys that changed are
/// written over what the file holds by then, so unknown keys and what another
/// window saved stay. A damaged file is set aside first; one from a newer
/// version, or that cannot be read, is never written.
class AppSettingsStore extends Notifier<AppSettings> {
  static const saveDelay = Duration(milliseconds: 400);

  final _changes = <(String, String)>{};
  Timer? _timer;
  Future<void> _chain = Future.value();
  bool _loaded = false, _told = false;

  @override
  AppSettings build() {
    ref.onDispose(() => _timer?.cancel());
    return const AppSettings();
  }

  /// Reads the file (once, at the start); saving works only after it.
  Future<void> load() async {
    try {
      final (found, raw) = await _read(await _file());
      if (!ref.mounted) return;
      final mine = state;
      if (found == _Found.good) {
        state = AppSettings({
          for (final e in raw.entries)
            if (e.value case final Map<String, Object?> m) e.key: m,
        });
      }
      _loaded = true;
      // Changed while it was read (a slow start).
      for (final (section, key) in {..._changes}) {
        set(section, key, mine.sections[section]?[key]);
      }
    } catch (_) {
      // No data folder: defaults, for this session only.
    }
  }

  /// [value]: anything JSON holds; null removes the key.
  void set(String section, String key, Object? value) {
    final old = state.sections[section] ?? const {};
    state = AppSettings({
      ...state.sections,
      section: {
        for (final e in old.entries)
          if (e.key != key) e.key: e.value,
        key: ?value,
      },
    });
    _changes.add((section, key));
    if (!_loaded) return;
    _timer?.cancel();
    _timer = Timer(saveDelay, flush);
  }

  /// Writes pending changes now. Never fails.
  Future<void> flush() {
    _timer?.cancel();
    if (!_loaded) return Future.value();
    return _chain = _chain.then((_) => _write());
  }

  Future<File> _file() async => File(p.join((await ref.read(appDataRootProvider)()).path, kSettingsFile));

  static Future<(_Found, Map<String, Object?>)> _read(File f) async {
    final List<int> bytes;
    try {
      if (!await f.exists()) return (_Found.none, const <String, Object?>{});
      bytes = await f.readAsBytes();
    } on FileSystemException {
      return (_Found.unusable, const <String, Object?>{});
    }
    try {
      final raw = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      if (raw['version'] case final num v when v > kSettingsVersion) return (_Found.unusable, raw);
      return (_Found.good, raw);
    } catch (_) {
      return (_Found.damaged, const <String, Object?>{});
    }
  }

  Future<void> _write() async {
    if (_changes.isEmpty || !ref.mounted) return;
    final now = state;
    final todo = {..._changes};
    _changes.clear();
    try {
      final f = await _file();
      final (found, raw) = await _read(f);
      if (found == _Found.unusable) return;
      final out = <String, Object?>{...raw, 'version': kSettingsVersion};
      if (found == _Found.good) {
        for (final (section, key) in todo) {
          final m = <String, Object?>{if (out[section] case final Map<String, Object?> old) ...old};
          final v = now.sections[section]?[key];
          v == null ? m.remove(key) : m[key] = v;
          out[section] = m;
        }
      } else {
        if (found == _Found.damaged) await f.copy(p.join(f.parent.path, kDamagedSettingsFile));
        out.addAll(now.sections);
      }
      await f.parent.create(recursive: true);
      await writeFileAtomically(f.path, (tmp) async {
        await File(tmp).writeAsString(const JsonEncoder.withIndent('  ').convert(out), flush: true);
      });
    } catch (_) {
      _changes.addAll(todo);
      if (_told || !ref.mounted) return;
      _told = true;
      ref.read(hintProvider.notifier).show(kSettingsNotSavedHint);
    }
  }
}

final appSettingsProvider = NotifierProvider<AppSettingsStore, AppSettings>(AppSettingsStore.new);
