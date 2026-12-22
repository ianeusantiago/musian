import 'dart:async';
import 'dart:io';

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
  final tmp = File('$path.$pid-${_serial++}.tmp');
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

/// Replaces [path] with [tmp]. Another program (indexer, antivirus) may hold
/// the target for an instant: a few short retries before giving up.
Future<void> replaceFile(String tmp, String path) async {
  for (var left = 5;; left--) {
    try {
      await File(tmp).rename(path);
      return;
    } on FileSystemException {
      if (left == 0) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }
}
