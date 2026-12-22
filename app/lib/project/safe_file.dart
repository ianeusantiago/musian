import 'dart:async';
import 'dart:io';

int _serial = 0;

/// Writes [path] so that the previous file survives any failure: [write]
/// fills a temporary file beside it (flushing what it writes), which then
/// replaces [path] in one step (`File.rename` is MoveFileEx with replace on
/// Windows). On an error the temporary file is removed, [path] is as it was
/// and the error is rethrown. [replace] is there for tests.
Future<T> writeFileAtomically<T>(
  String path,
  Future<T> Function(String tmpPath) write, {
  Future<void> Function(String tmpPath, String path)? replace,
}) async {
  // Unique per process and call: two instances may save the same project.
  final tmp = File('$path.$pid-${_serial++}.tmp');
  try {
    final r = await write(tmp.path);
    await (replace ?? _rename)(tmp.path, path);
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

Future<void> _rename(String tmp, String path) => File(tmp).rename(path);
