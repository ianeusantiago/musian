import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../project/document.dart';
import '../project/safe_file.dart';
import '../project/sample_cache.dart';
import '../theme/settings.dart';
import 'hint.dart';
import 'history.dart';
import 'project_file.dart';
import 'save_dialog.dart';

/// Copies hold every sample, so a big project's add up.
const kAutosaveMaxBytes = 1 << 30;

/// Kept whatever their size.
const _kAlwaysKeep = 2;

const _recovered = ' (recuperado)';
const _lockName = 'lock', _closedName = 'closed', _infoName = 'session.json';

/// The app's own data folder (automatic copies, templates).
final appDataRootProvider =
    Provider<Future<Directory> Function()>((ref) => getApplicationSupportDirectory);

final autosaveClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final autosaveTimerProvider =
    Provider<Timer Function(Duration, void Function(Timer))>((ref) => Timer.periodic);

final autosaveMaxBytesProvider = Provider<int>((ref) => kAutosaveMaxBytes);

/// Work a session that ended without closing left behind.
class RecoveryOffer {
  const RecoveryOffer({required this.dir, required this.name, required this.projectPath, required this.time});
  final String dir;
  final String name;

  /// The project's own file; null if it was never saved.
  final String? projectPath;

  /// When the newest copy was written.
  final DateTime time;
}

class AutosaveState {
  const AutosaveState({this.offers = const []});
  final List<RecoveryOffer> offers;
}

/// Copies the project to the app's data folder every few minutes (a setting)
/// while it has unsaved changes, and offers the last copy after a crash. The user's own
/// file is never written.
///
/// Each running app has a folder `autosave/<session>/`:
/// - `lock`, held open: Windows releases it however the process ends, so a
///   locked folder belongs to a running app;
/// - `<time>-<n> <name>.musian`, the copies;
/// - `closed`, the number of the last copy whose work is saved or was given up
///   (empty: all of them). An unlocked folder with a newer copy is a crash.
class Autosave extends Notifier<AutosaveState> {
  Timer? _timer;
  bool _started = false;
  Future<void> _chain = Future.value();

  Directory? _dir;
  RandomAccessFile? _lock;

  /// Number of the next copy, and the last one written to `closed`.
  int _serial = 0;
  int? _closedAt;

  /// The last copy and its content, to skip identical ones.
  File? _lastCopy;
  String? _last;
  bool _warned = false;
  bool _recovering = false;

  /// Locks held on the crashed sessions being offered: one window asks.
  final _claims = <String, RandomAccessFile>{};

  @override
  AutosaveState build() {
    ref.listen(projectFileProvider.select((f) => f.dirty), (was, dirty) {
      // Saved, or replaced after the user agreed: nothing left to recover.
      if (was == true && !dirty) _run(_markClosed);
    });
    ref.listen(settingsProvider.select((s) => (s.autosave, s.autosaveMinutes)), (_, _) => _arm());
    ref.onDispose(() {
      _timer?.cancel();
      for (final l in [?_lock, ..._claims.values]) {
        _release(l);
      }
    });
    return const AutosaveState();
  }

  HintNotifier get _hint => ref.read(hintProvider.notifier);
  DateTime get _utcNow => ref.read(autosaveClockProvider)().toUtc();

  /// Completes when the work queued so far is done.
  Future<void> get idle => _chain;

  /// One operation at a time, in order. [f] handles its own errors; any other
  /// must not stop the queue.
  Future<T?> _run<T>(Future<T> Function() f) {
    final r = _chain.then<T?>((_) async {
      if (!ref.mounted) return null;
      try {
        return await f();
      } catch (_) {
        return null;
      }
    });
    _chain = r;
    return r;
  }

  /// Starts the timer and looks for crashed sessions.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _arm();
    await _run(() async {
      final offers = await _scan();
      if (ref.mounted) state = AutosaveState(offers: offers);
    });
    unawaited(_run(_cleanSamples));
  }

  /// "Limpar samples sem uso": the same clean-up on demand. The bytes freed, or
  /// null when it could not be done. Nothing this or another open Musian uses
  /// or may go back to (undo, earlier projects), nor work to recover.
  Future<int?> cleanSamples() => _run(_cleanSamples);

  /// Turned off, only the timed copies stop: the one before the project is
  /// replaced is still made.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    final s = ref.read(settingsProvider);
    if (!_started || !s.autosave) return;
    _timer = ref.read(autosaveTimerProvider)(Duration(minutes: s.autosaveMinutes), (_) => unawaited(now()));
  }

  /// Extracted samples of dead sessions, but for those with work to recover.
  /// One that does not say what it uses keeps all that its process had marked.
  Future<int> _cleanSamples() async {
    final keep = <String>{}, keepOwners = <int>{};
    for (final d in await _sessions()) {
      if (_copies(d).isEmpty || _isClosed(d)) continue;
      Object? info;
      try {
        info = jsonDecode(File(p.join(d.path, _infoName)).readAsStringSync());
      } catch (_) {
        // Missing or damaged.
      }
      if (info case {'samples': final List<Object?> samples}) {
        keep.addAll(samples.whereType<String>());
      } else {
        keepOwners.add(int.parse(p.basename(d.path).split('-')[1]));
      }
    }
    if (!ref.mounted) return 0;
    return SampleCache.clean(await ref.read(projectCacheRootProvider)(), keep, keepOwners);
  }

  /// Copies the project now if it has unsaved changes not yet copied. True
  /// when they are safe in a copy.
  Future<bool> now() async => _started && (await _run(_save) ?? false);

  Future<Directory> _root() async =>
      Directory(p.join((await ref.read(appDataRootProvider)()).path, 'autosave'));

  Future<bool> _save() async {
    // One left incomplete is copied as it is.
    final history = ref.read(historyProvider.notifier);
    if (history.busy) await history.settled();
    if (!ref.mounted) return false;
    final file = ref.read(projectFileProvider);
    if (!file.dirty || file.busy) return false;
    try {
      final doc = captureDocument(ref);
      final json = jsonEncode(doc.toJson());
      if (json == _last && (_lastCopy?.existsSync() ?? false)) return true;
      final dir = await _session();
      if (!_started) return false; // the app is closing
      final time = _utcNow;
      await writeFileAtomically(p.join(dir.path, _infoName), (tmp) => File(tmp).writeAsString(
          jsonEncode({
            'name': file.name,
            'path': file.path,
            'samples': [...ref.read(projectFileProvider.notifier).sampleFolders],
          }),
          flush: true));
      if (!_started) return false; // closed meanwhile: `closed` would not cover it
      final n = '${_serial++}'.padLeft(4, '0');
      final copy = p.join(dir.path, '${_stamp(time)}-$n ${_shortName(file.name)}.$kProjectExt');
      await ref.read(projectFileProvider.notifier).writeDocument(copy, doc);
      if (!ref.mounted) return true;
      if (ref.read(projectFileProvider).dirty) {
        _last = json;
        _lastCopy = File(copy);
      } else {
        // Saved while the copy was being written.
        await _markClosed();
      }
      _warned = false;
      await _prune(copy);
      return true;
    } catch (_) {
      if (!_warned && ref.mounted) {
        _hint.show('As cópias automáticas não estão funcionando', duration: const Duration(seconds: 10));
      }
      _warned = true;
      return false;
    }
  }

  /// This app's folder, created and locked on the first copy.
  Future<Directory> _session() async {
    final have = _dir;
    // Someone may clean the data folder while the app runs.
    if (have != null && have.existsSync()) return have;
    if (_lock case final l?) _release(l);
    _lock = null;
    final id = math.Random().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    final dir = Directory(p.join((await _root()).path, '${_stamp(_utcNow)}-$pid-$id'));
    await dir.create(recursive: true);
    _lock = _tryLock(dir.path);
    if (_lock == null) throw FileSystemException('session lock', dir.path);
    _closedAt = null;
    return _dir = dir;
  }

  /// Every copy so far, one being written included, needs no recovery. A few
  /// bytes, so written at once.
  Future<void> _markClosed() async {
    _last = null;
    final dir = _dir;
    final at = _serial - 1;
    if (dir == null || _closedAt == at) return;
    File(p.join(dir.path, _closedName)).writeAsStringSync('$at', flush: true);
    _closedAt = at;
  }

  static bool _isClosed(Directory d) {
    final f = File(p.join(d.path, _closedName));
    if (!f.existsSync()) return false;
    final at = int.tryParse(f.readAsStringSync());
    return at == null || _copies(d).every((c) => _numberOf(c) <= at);
  }

  /// The app is closing and the user agreed to it. Does not wait for a copy
  /// being written: this session is over either way.
  Future<void> closeCleanly() async {
    _timer?.cancel();
    _started = false;
    try {
      await _markClosed();
    } on FileSystemException {
      // The worst case is an offer to recover at the next start.
    }
  }

  /// Keeps the newest copies (as many as the setting says) of this session and the properly
  /// closed ones, up to [kAutosaveMaxBytes] (the 2 newest whatever their
  /// size). Running and crashed sessions are left alone. Tried again after the
  /// next copy, so nothing here is worth an error.
  Future<void> _prune(String justWritten) async {
    final locks = <Directory, RandomAccessFile>{};
    try {
      final others = <({File file, String time, int number})>[];
      for (final d in await _sessions()) {
        if (p.equals(d.path, _dir!.path) || _claims.containsKey(d.path)) continue;
        try {
          // Without copies: an app that died before its first one, or one that
          // is writing it now.
          if (!_isClosed(d) && (_copies(d).isNotEmpty || !_isOld(d))) continue;
          final lock = _tryLock(d.path);
          if (lock == null) continue;
          locks[d] = lock;
          // The clock may have been set back in there: no copy counts as older
          // than one it came after.
          var time = '';
          for (final c in _copies(d).reversed) {
            final own = p.basename(c.path).substring(0, _kStampLength);
            if (own.compareTo(time) > 0) time = own;
            others.add((file: c, time: time, number: _numberOf(c)));
          }
        } on FileSystemException {
          // Unreadable: left alone.
        }
      }
      others.sort((a, b) {
        final t = b.time.compareTo(a.time);
        if (t != 0) return t;
        final d = a.file.parent.path.compareTo(b.file.parent.path);
        return d != 0 ? d : b.number.compareTo(a.number);
      });
      // The running session's work is the newest there is, whatever the clock
      // says of the others.
      final queue = [
        File(justWritten),
        for (final c in _copies(_dir!)) if (!p.equals(c.path, justWritten)) c,
        for (final o in others) o.file,
      ];
      final max = ref.read(autosaveMaxBytesProvider), keep = ref.read(settingsProvider).autosaveKeep;
      var kept = 0, bytes = 0, full = false;
      final drop = <File>[];
      for (final f in queue) {
        try {
          bytes += f.lengthSync();
        } on FileSystemException {
          continue; // gone, or not ours to judge
        }
        full = full || kept >= keep || (kept >= _kAlwaysKeep && bytes > max);
        full ? drop.add(f) : kept++;
      }
      for (final f in drop.reversed) {
        _tryDelete(f);
      }
    } on FileSystemException {
      // See above.
    } finally {
      for (final MapEntry(key: dir, value: lock) in locks.entries) {
        _release(lock);
        _removeSession(dir);
      }
    }
  }

  /// Removes what a dead session without copies left, by name, and its folder
  /// if that leaves it empty: anything else in there is the user's.
  static void _removeSession(Directory d) {
    try {
      final files = d.listSync(followLinks: false).whereType<File>().toList();
      for (final f in files) {
        if (isTemporaryName(p.basename(f.path))) _tryDelete(f);
      }
      if (_copies(d).isNotEmpty) return;
      for (final f in files) {
        if (const {_lockName, _closedName, _infoName}.contains(p.basename(f.path))) _tryDelete(f);
      }
      if (d.listSync(followLinks: false).isEmpty) d.deleteSync();
    } on FileSystemException {
      // Next time.
    }
  }

  static void _tryDelete(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // In use: next time. The others still go.
    }
  }

  static bool _isOld(Directory d) =>
      d.statSync().modified.isBefore(DateTime.now().subtract(const Duration(days: 1)));

  /// Folders named like a session's; any other is not ours.
  Future<List<Directory>> _sessions() async {
    final root = await _root();
    if (!root.existsSync()) return [];
    return [
      for (final d in root.listSync(followLinks: false))
        if (d is Directory && _sessionName.hasMatch(p.basename(d.path))) d,
    ];
  }

  /// Crashed sessions, newest work first; claims each one.
  Future<List<RecoveryOffer>> _scan() async {
    final offers = <RecoveryOffer>[];
    for (final d in await _sessions()) {
      try {
        final copies = _copies(d);
        if (copies.isEmpty) continue;
        final lock = _tryLock(d.path);
        if (lock == null) continue; // running, or another window is asking
        // Looked at under the lock: the other app may have closed just now.
        if (_isClosed(d)) {
          _release(lock);
          continue;
        }
        _claims[d.path] = lock;
        Object? info;
        try {
          info = jsonDecode(File(p.join(d.path, _infoName)).readAsStringSync());
        } catch (_) {
          // The copy's own name will do.
        }
        final (name, path) = switch (info) {
          {'name': final String n, 'path': final String? f} => (n, f),
          _ => (_nameOf(copies.first), null),
        };
        offers.add(RecoveryOffer(dir: d.path, name: name, projectPath: path, time: _timeOf(copies.first)));
      } on FileSystemException {
        // Unreadable folder: the others still count.
      }
    }
    return offers..sort((a, b) => b.time.compareTo(a.time));
  }

  /// Opens the newest readable copy of [o] as an unsaved project. The caller
  /// has nothing to ask: unsaved work in the current project is copied first.
  /// Other offers wait for the next start, so none replaces this one.
  Future<bool> recover(RecoveryOffer o) async {
    if (_recovering || !_claims.containsKey(o.dir)) return false;
    _recovering = true;
    try {
      await now();
      final file = ref.read(projectFileProvider.notifier);
      final copies = _copies(Directory(o.dir));
      for (final (i, c) in copies.indexed) {
        final name = i == 0 ? o.name : _nameOf(c);
        final label = name.endsWith(_recovered) ? name : '$name$_recovered';
        if (!await file.openCopy(c.path, label: label, dirty: true)) continue;
        if (i > 0) {
          _hint.show('A última cópia estava danificada: aberta a anterior, de ${formatCopyTime(_timeOf(c))}',
              duration: const Duration(seconds: 10));
        }
        // Until it is safe in this session the old one stays recoverable.
        if (await now()) await _run(() => _closeOther(o.dir));
        await later();
        return true;
      }
    } on FileSystemException {
      // Same message as unreadable copies.
    } finally {
      _recovering = false;
    }
    if (ref.mounted && ref.read(hintProvider) != kNewerProjectHint) {
      _hint.show('Não foi possível recuperar este projeto');
    }
    return false;
  }

  /// Does not offer [o] again. Its copies leave with the rotation.
  Future<void> discard(RecoveryOffer o) async {
    if (_recovering) return;
    await _run(() => _closeOther(o.dir));
    if (_claims.remove(o.dir) case final l?) _release(l);
    if (ref.mounted) state = AutosaveState(offers: [for (final x in state.offers) if (x.dir != o.dir) x]);
  }

  /// Asks again at the next start.
  Future<void> later() async {
    _claims.values.forEach(_release);
    _claims.clear();
    if (ref.mounted) state = const AutosaveState();
  }

  Future<void> _closeOther(String dir) => File(p.join(dir, _closedName)).writeAsString('', flush: true);

  /// Copies in [d], newest first.
  static List<File> _copies(Directory d) => d
      .listSync(followLinks: false)
      .whereType<File>()
      .where((f) => _copyName.hasMatch(p.basename(f.path)))
      .toList()
    ..sort((a, b) => _numberOf(b).compareTo(_numberOf(a)));

  /// Null when another handle holds it.
  static RandomAccessFile? _tryLock(String dir) => tryLockFile(p.join(dir, _lockName));

  static void _release(RandomAccessFile f) => releaseLock(f);
}

/// `<stamp>-<pid>-<8 hex digits>`.
final _sessionName = RegExp(r'^\d{8}T\d{9}-\d+-[0-9a-f]{8}$');

final _copyName = RegExp('^(\\d{8}T\\d{9})-(\\d+) (.*)\\.$kProjectExt\$');

/// The project and the time in the name of an automatic copy; null for any
/// other file.
({String name, DateTime time})? parseCopyName(String fileName) =>
    _copyName.hasMatch(fileName) ? (name: _nameOf(File(fileName)), time: _timeOf(File(fileName))) : null;

const _kStampLength = 18;

/// `20260101T121000000`, UTC: sorts by time.
String _stamp(DateTime utc) => utc.toIso8601String().substring(0, 23).replaceAll(RegExp('[-:.]'), '');

DateTime _timeOf(File copy) {
  final s = _copyName.firstMatch(p.basename(copy.path))!.group(1)!;
  int at(int from, int to) => int.parse(s.substring(from, to));
  return DateTime.utc(at(0, 4), at(4, 6), at(6, 8), at(9, 11), at(11, 13), at(13, 15), at(15, 18));
}

int _numberOf(File copy) => int.parse(_copyName.firstMatch(p.basename(copy.path))!.group(2)!);

String _nameOf(File copy) => _copyName.firstMatch(p.basename(copy.path))!.group(3)!;

/// Short: the data folder's path is long already.
String _shortName(String name) {
  final s = String.fromCharCodes(safeFileName(name).runes.take(40)).trim();
  return s.isEmpty ? kUntitled : s;
}

/// `22/12 às 14:05`, local time.
String formatCopyTime(DateTime t) {
  final l = t.toLocal();
  String two(int v) => '$v'.padLeft(2, '0');
  return '${two(l.day)}/${two(l.month)} às ${two(l.hour)}:${two(l.minute)}';
}

final autosaveProvider = NotifierProvider<Autosave, AutosaveState>(Autosave.new);
