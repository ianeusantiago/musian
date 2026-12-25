import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

int _serial = 0;

/// Writes [path] so that the previous file survives any failure: [write]
/// fills a temporary file beside it (flushing what it writes), which then
/// replaces [path] in one step (`File.rename` is MoveFileEx with replace on
/// Windows). On an error the temporary file is removed, [path] is as it was
/// and the error is rethrown. [replace] swaps the last step (default
/// [replaceFile]).
Future<T> writeFileAtomically<T>(
  String path,
  Future<T> Function(String tmpPath) write, {
  Future<void> Function(String tmpPath, String path)? replace,
}) async {
  // Unique per process and call: two instances may save the same project.
  // Short, so a long file name still fits.
  final folder = File(path).parent;
  await _sweep(folder);
  final tmp = File(p.join(folder.path, '~musian-$pid-${_serial++}.tmp'));
  try {
    final r = await write(tmp.path);
    await (replace ?? replaceFile)(tmp.path, path);
    return r;
  } catch (_) {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } on FileSystemException {
      // The original error matters more than a stray temporary file.
    }
    rethrow;
  }
}

/// Removes temporary files a crash left in [folder]; recent ones may belong
/// to another instance that is saving now.
Future<void> _sweep(Directory folder) async {
  try {
    final old = DateTime.now().subtract(const Duration(days: 1));
    await for (final f in folder.list(followLinks: false)) {
      if (f is File && _tmpName.hasMatch(p.basename(f.path)) && (await f.lastModified()).isBefore(old)) {
        await f.delete();
      }
    }
  } on FileSystemException {
    // Housekeeping only.
  }
}

/// Opens and locks [path], created if needed; null when another handle holds
/// it. Windows drops the lock however the process ends.
RandomAccessFile? tryLockFile(String path) {
  RandomAccessFile? f;
  try {
    f = File(path).openSync(mode: FileMode.append);
    f.lockSync(FileLock.exclusive);
    return f;
  } on FileSystemException {
    f?.closeSync();
    return null;
  }
}

void releaseLock(RandomAccessFile f) {
  try {
    f.closeSync();
  } on FileSystemException {
    // Already gone.
  }
}

/// [name] is a temporary file of [writeFileAtomically].
bool isTemporaryName(String name) => _tmpName.hasMatch(name);

final _tmpName = RegExp(r'^~musian-\d+-\d+\.tmp$');

/// Replaces [path] with [tmp].
Future<void> replaceFile(String tmp, String path) => _retried(() => File(tmp).rename(path));

/// Deletes [path], if it is there.
Future<void> deleteFile(String path) => _retried(() async {
      if (await File(path).exists()) await File(path).delete();
    });

/// Another program (indexer, antivirus) may hold a file for an instant: a few
/// short retries before giving up.
Future<void> _retried(Future<void> Function() work) async {
  for (var left = 5;; left--) {
    try {
      await work();
      return;
    } on FileSystemException {
      if (left == 0) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }
}
