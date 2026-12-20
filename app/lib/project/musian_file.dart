import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'document.dart';

class SaveResult {
  const SaveResult(this.missing);

  /// File names of samples that could not be read and were left out.
  final List<String> missing;
}

class LoadedProject {
  const LoadedProject(this.doc, this.samplePaths);
  final ProjectDocument doc;

  /// Sample key -> absolute extracted file.
  final Map<String, String> samplePaths;
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

String _safeName(String name) => name.replaceAll(RegExp(r'[^\w.\- ()]'), '_');

/// Writes [doc] (whose `samples` map key -> source path) to [path] as a zip:
/// `project.json` + `samples/<sha1-8>_<name>`. Zipping runs off the UI
/// isolate; the file appears atomically (`<path>.tmp` renamed over [path]).
/// Clips/channels whose source file is unreadable are left out and reported.
Future<SaveResult> writeMusianFile(String path, ProjectDocument doc) async {
  final tmp = File('$path.tmp');
  try {
    final missing = await Isolate.run(() => _write(tmp.path, doc));
    await tmp.rename(path);
    return SaveResult(missing);
  } catch (_) {
    if (tmp.existsSync()) tmp.deleteSync();
    rethrow;
  }
}

List<String> _write(String tmpPath, ProjectDocument doc) {
  final archive = Archive();
  final entryOf = <String, String>{}; // key -> "samples/<file>"
  final added = <String>{};
  final missing = <String>[];
  for (final e in doc.samples.entries) {
    final src = File(e.value);
    Uint8List bytes;
    try {
      bytes = src.readAsBytesSync();
    } on FileSystemException {
      final n = _baseName(e.value);
      if (!missing.contains(n)) missing.add(n);
      continue;
    }
    final hash = sha1.convert(bytes).toString().substring(0, 8);
    final entry = 'samples/${hash}_${_safeName(_baseName(e.value))}';
    entryOf[e.key] = entry;
    if (added.add(entry)) {
      archive.addFile(ArchiveFile.bytes(entry, bytes));
    }
  }
  final out = doc.copyWith(
    tracks: [
      for (final t in doc.tracks)
        TrackDoc(
          id: t.id,
          name: t.name,
          colorIndex: t.colorIndex,
          volume: t.volume,
          pan: t.pan,
          mute: t.mute,
          solo: t.solo,
          insert: t.insert,
          clips: [for (final c in t.clips) if (c.isPattern || entryOf.containsKey(c.sample)) c],
        ),
    ],
    channels: [for (final c in doc.channels) if (c.isSynth || c.isLayer || entryOf.containsKey(c.sample)) c],
    samples: entryOf,
  );
  archive.addFile(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(out.toJson()))));
  final zip = ZipEncoder().encodeBytes(archive);
  File(tmpPath).writeAsBytesSync(zip, flush: true);
  return missing;
}

/// Opens [path], extracts its samples to `cacheRoot/<sha1(path+mtime)>/samples/`
/// and returns the parsed document. Throws [FormatException],
/// [UnsupportedProjectVersion] or an IO/archive error; nothing is left in
/// [cacheRoot] on failure.
Future<LoadedProject> readMusianFile(String path, {required Directory cacheRoot}) async {
  final file = File(path);
  final stamp = file.statSync().modified.toIso8601String();
  final id = sha1.convert(utf8.encode('$path|$stamp')).toString();
  final finalDir = Directory('${cacheRoot.path}${Platform.pathSeparator}$id');
  final partDir = Directory('${finalDir.path}.part');

  try {
    if (partDir.existsSync()) partDir.deleteSync(recursive: true);
    final r = await Isolate.run(() => _read(path, partDir.path));
    final doc = ProjectDocument.fromJson(jsonDecode(r.json) as Map);
    // Validate everything inside the .part dir before touching finalDir.
    final partSamples = p.join(partDir.path, 'samples');
    final rel = <String, String>{};
    for (final e in doc.samples.entries) {
      final m = _sampleValue.firstMatch(e.value);
      final name = m?.group(1);
      if (name == null || name == '.' || name == '..') {
        throw FormatException('bad sample path "${e.value}"');
      }
      final full = p.join(partSamples, name);
      if (!p.isWithin(partSamples, full)) {
        throw FormatException('bad sample path "${e.value}"');
      }
      if (!File(full).existsSync()) throw FormatException('missing sample ${e.value}');
      rel[e.key] = name;
    }
    if (finalDir.existsSync()) finalDir.deleteSync(recursive: true);
    partDir.renameSync(finalDir.path);
    return LoadedProject(doc, {
      for (final e in rel.entries) e.key: p.join(finalDir.path, 'samples', e.value),
    });
  } on FormatException {
    rethrow;
  } on UnsupportedProjectVersion {
    rethrow;
  } catch (e) {
    // Archive/IO errors from a damaged file surface as one error type.
    throw FormatException('cannot read project: $e');
  } finally {
    if (partDir.existsSync()) partDir.deleteSync(recursive: true);
  }
}

/// `samples/<name>`: one segment of safe characters (no separators, colon, `..`).
final _sampleValue = RegExp(r'^samples/([\w.\- ()]+)$');

({String json}) _read(String path, String partPath) {
  final archive = ZipDecoder().decodeBytes(File(path).readAsBytesSync(), verify: true);
  final pj = archive.findFile('project.json');
  if (pj == null) throw const FormatException('project.json missing');
  final json = utf8.decode(pj.content);
  final samples = Directory('$partPath${Platform.pathSeparator}samples')
    ..createSync(recursive: true);
  for (final f in archive) {
    if (!f.isFile || !f.name.startsWith('samples/')) continue;
    // Only the last path segment is used: no zip-slip.
    final name = _baseName(f.name);
    if (name.isEmpty || name == '.' || name == '..' || name != _safeName(name)) continue;
    File('${samples.path}${Platform.pathSeparator}$name')
        .writeAsBytesSync(f.content, flush: true);
  }
  return (json: json);
}
