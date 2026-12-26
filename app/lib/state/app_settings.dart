import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../project/safe_file.dart';
import 'autosave.dart';
import 'hint.dart';

const kSettingsVersion = 1;
const kSettingsFile = 'settings.json';

/// Copy of a damaged [kSettingsFile], kept when it is written again.
const kDamagedSettingsFile = 'settings.danificado.json';
const kNewerSettingsHint =
    'As configurações são de uma versão mais nova do Musian: o que mudar agora não fica guardado';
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

enum _Found { none, good, damaged, newer, unreadable }

/// One change to a value: gives the new one from what the file holds.
typedef _Edit = ({String section, String key, Object? Function(Object? old) apply});

/// One JSON file in the app's data folder. Changes are made again on what the
/// file holds when it is written, under a lock, so unknown keys and what
/// another window saved stay (lists and maps: item by item). A damaged file is
/// set aside first; one from a newer version is never written, one that cannot
/// be read is tried again.
class AppSettingsStore extends Notifier<AppSettings> {
  static const saveDelay = Duration(milliseconds: 400);

  final _edits = <_Edit>[];
  Timer? _timer;
  Future<void> _chain = Future.value();

  /// [load] ran; it got the file (or saw that there is none).
  bool _loaded = false, _seen = false;
  bool _told = false;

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
      _loaded = true;
      if (found != _Found.unreadable) _seen = true;
      if (found == _Found.good) _take(raw);
      if (_edits.isNotEmpty) _later(); // changed while it was read (a slow start)
    } catch (_) {
      // No data folder: defaults, for this session only.
    }
  }

  /// [value]: anything JSON holds; null removes the key.
  void set(String section, String key, Object? value) => _edit(section, key, (_) => value);

  /// Sets the value [change] makes of the one before (of the file's too, when
  /// it is written).
  void update(String section, String key, Object? Function(Object? old) change) => _edit(section, key, change);

  /// Adds [item] to a list of strings, once.
  void addItem(String section, String key, String item) => _edit(section, key, (old) {
        final l = old is List<Object?> ? old : const <Object?>[];
        return l.contains(item) ? l : [...l, item];
      });

  void removeItem(String section, String key, String item) => _edit(section, key,
      (old) => old is List<Object?> ? [for (final x in old) if (x != item) x] : old);

  /// Sets one entry of a map; null removes it.
  void setEntry(String section, String key, String entry, Object? value) => _edit(section, key, (old) {
        final m = old is Map<String, Object?> ? old : const <String, Object?>{};
        return {
          for (final e in m.entries)
            if (e.key != entry) e.key: e.value,
          entry: ?value,
        };
      });

  void _edit(String section, String key, Object? Function(Object? old) apply) {
    final e = (section: section, key: key, apply: apply);
    state = AppSettings(_applied(state.sections, [e]));
    _edits.add(e);
    if (_loaded) _later();
  }

  void _later() {
    _timer?.cancel();
    _timer = Timer(saveDelay, flush);
  }

  static Map<String, Map<String, Object?>> _sections(Map<String, Object?> raw) => {
        for (final e in raw.entries)
          if (e.value case final Map<String, Object?> m) e.key: m,
      };

  static Map<String, Map<String, Object?>> _applied(
      Map<String, Map<String, Object?>> sections, List<_Edit> edits) {
    final out = {...sections};
    for (final e in edits) {
      final m = {...?out[e.section]};
      final v = e.apply(m[e.key]);
      v == null ? m.remove(e.key) : m[e.key] = v;
      out[e.section] = m;
    }
    return out;
  }

  /// What the file holds, with the changes not written yet.
  void _take(Map<String, Object?> raw) => state = AppSettings(_applied(_sections(raw), _edits));

  /// Writes pending changes now. Never fails.
  Future<void> flush() {
    _timer?.cancel();
    if (!_loaded) return Future.value();
    return _chain = _chain.then((_) => _write());
  }

  /// Changes that are not in the file yet.
  bool get pending => _edits.isNotEmpty;

  /// Set while closing: an attempt gives up soon.
  bool _closing = false;
  static const _closeLimit = Duration(seconds: 1);

  /// [flush] when the app closes: one short attempt, then closing goes on.
  Future<void> close() async {
    _closing = true;
    try {
      await flush().timeout(_closeLimit, onTimeout: () {});
    } finally {
      _closing = false;
    }
  }

  Future<File> _file() async => File(p.join((await ref.read(appDataRootProvider)()).path, kSettingsFile));

  static Future<(_Found, Map<String, Object?>)> _read(File f) async {
    final List<int> bytes;
    try {
      if (!await f.exists()) return (_Found.none, const <String, Object?>{});
      bytes = await f.readAsBytes();
    } on FileSystemException {
      return (_Found.unreadable, const <String, Object?>{});
    }
    try {
      final raw = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      if (raw['version'] case final num v when v > kSettingsVersion) return (_Found.newer, raw);
      return (_Found.good, raw);
    } catch (_) {
      return (_Found.damaged, const <String, Object?>{});
    }
  }

  /// The other windows wait meanwhile; Windows drops it with the process.
  Future<RandomAccessFile> _lock(File settings) async {
    for (var left = 100;; left--) {
      if (_closing) left = math.min(left, 5);
      if (tryLockFile('${settings.path}.lock') case final l?) return l;
      if (left == 0) throw FileSystemException('Locked', settings.path);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  Future<void> _write() async {
    if (_edits.isEmpty || !ref.mounted) return;
    final todo = [..._edits];
    final now = state.sections;
    RandomAccessFile? lock;
    try {
      final f = await _file();
      await f.parent.create(recursive: true);
      lock = await _lock(f);
      final (found, raw) = await _read(f);
      if (found == _Found.newer) {
        if (!_told && ref.mounted) ref.read(hintProvider.notifier).show(kNewerSettingsHint, duration: const Duration(seconds: 10));
        _told = true;
        return;
      }
      if (found == _Found.unreadable) throw FileSystemException('Unreadable', f.path);
      if (found == _Found.damaged) await f.copy(p.join(f.parent.path, kDamagedSettingsFile));
      final sections = found == _Found.good ? _applied(_sections(raw), todo) : now;
      final out = <String, Object?>{...raw, ...sections, 'version': kSettingsVersion};
      await writeFileAtomically(f.path, (tmp) async {
        await File(tmp).writeAsString(const JsonEncoder.withIndent('  ').convert(out), flush: true);
      });
      if (!ref.mounted) return;
      _edits.removeRange(0, todo.length);
      if (!_seen) {
        _seen = true;
        _take(out);
      } else {
        // The lists changed here now hold what other windows added.
        state = AppSettings(_applied({
          for (final e in state.sections.entries)
            e.key: {
              ...e.value,
              for (final t in todo)
                if (t.section == e.key) t.key: ?sections[t.section]?[t.key],
            },
        }, _edits));
      }
    } catch (_) {
      // The changes stay pending: the next one, or closing, tries again.
      if (_told || !ref.mounted) return;
      _told = true;
      ref.read(hintProvider.notifier).show(kSettingsNotSavedHint);
    } finally {
      if (lock != null) releaseLock(lock);
    }
  }
}

final appSettingsProvider = NotifierProvider<AppSettingsStore, AppSettings>(AppSettingsStore.new);
