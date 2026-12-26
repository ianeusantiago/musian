import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'safe_file.dart';

/// Which folders of extracted samples this app uses. Each one is marked by a
/// file beside it, `<folder>.<pid>-<n>.use`, held locked until the app ends
/// however it ends: a mark that can be locked belongs to a dead app.
class SampleCache {
  final _marks = <String, RandomAccessFile>{};
  static int _serial = 0;

  /// Part of the folders' names: apps with the same project open do not share
  /// one, which the second would replace under the first.
  final String owner = '$pid-${Random().nextInt(1 << 32)}';

  /// Folders used since the app started. All of them: undo and the copies of
  /// missing samples may go back to an earlier project.
  Set<String> get folders => _marks.keys.toSet();

  /// Marks [folder] of [root] as in use; call before it is filled.
  void claim(Directory root, String folder) {
    if (_marks.containsKey(folder)) return;
    root.createSync(recursive: true);
    for (var left = 5;; left--) {
      final path = p.join(root.path, '$folder.$pid-${_serial++}.use');
      if (tryLockFile(path) case final lock?) {
        _marks[folder] = lock;
        return;
      }
      // Another app's clean-up may be looking at it: a new one, then.
      if (left == 0) throw FileSystemException('sample folder mark', path);
    }
  }

  void release() {
    _marks.values.forEach(releaseLock);
    _marks.clear();
  }

  /// Deletes the folders of [root] whose marks all belong to dead apps, except
  /// [keep] and those that a process of [keepOwners] marked. One without any
  /// mark is never touched: nobody knows who uses it. Tells how many bytes went.
  static Future<int> clean(Directory root, Set<String> keep, [Set<int> keepOwners = const {}]) async {
    if (!root.existsSync()) return 0;
    var freed = 0;
    final marked = <String>{}, used = {...keep};
    final folders = <Directory>[];
    final marks = <String, List<File>>{};
    for (final e in root.listSync(followLinks: false)) {
      final name = p.basename(e.path);
      if (e is Directory && _folderName.hasMatch(name)) folders.add(e);
      final mark = e is File ? _markName.firstMatch(name) : null;
      if (mark == null) continue;
      final folder = mark.group(1)!;
      if (keepOwners.contains(int.parse(mark.group(2)!))) used.add(folder);
      final lock = tryLockFile(e.path);
      if (lock == null) {
        used.add(folder);
        continue;
      }
      releaseLock(lock);
      marked.add(folder);
      marks.putIfAbsent(folder, () => []).add(e as File);
    }
    for (final d in folders) {
      final name = p.basename(d.path);
      if (name.endsWith(_dead)) {
        freed += await _delete(d); // left by a clean-up that was cut short
        continue;
      }
      final folder = name.substring(0, 40);
      if (!marked.contains(folder) || used.contains(folder)) continue;
      // Someone may have opened that project just now. Moved away in one step,
      // so whoever opens it from here on gets a new folder.
      if (_inUse(root, folder)) continue;
      try {
        final dead = d.renameSync('${d.path}$_dead');
        freed += await _delete(dead);
      } on FileSystemException {
        // A file in it is open: it stays.
      }
    }
    // A mark goes after its folder: without it, the folder would stay forever.
    for (final MapEntry(key: folder, value: files) in marks.entries) {
      if (_exists(root, folder)) continue;
      for (final f in files) {
        await _delete(f);
      }
    }
    return freed;
  }

  static bool _exists(Directory root, String folder) =>
      ['', '.part'].any((s) => Directory(p.join(root.path, '$folder$s')).existsSync());

  static bool _inUse(Directory root, String folder) => root.listSync(followLinks: false).any((e) {
        if (_markName.firstMatch(p.basename(e.path))?.group(1) != folder) return false;
        final lock = tryLockFile(e.path);
        if (lock != null) releaseLock(lock);
        return lock == null;
      });

  static const _dead = '.dead';

  static Future<int> _delete(FileSystemEntity e) async {
    try {
      final size = e is! Directory
          ? 0
          : e.listSync(recursive: true, followLinks: false).whereType<File>().fold(0, (n, f) => n + f.lengthSync());
      await e.delete(recursive: true);
      return size;
    } on FileSystemException {
      // Tried again at the next start.
      return 0;
    }
  }

  static final _folderName = RegExp(r'^[0-9a-f]{40}(\.part)?(\.dead)?$');
  static final _markName = RegExp(r'^([0-9a-f]{40})\.(\d+)-\d+\.use$');
}
