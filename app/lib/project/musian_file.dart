import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'document.dart';
import 'safe_file.dart';
import 'sample_cache.dart';

class SaveResult {
  const SaveResult({this.missing = const [], this.missingPaths = const {}, this.entries = const {}, this.backup});

  /// File names of samples with no copy anywhere: kept in the project, marked
  /// missing.
  final List<String> missing;
  final Set<String> missingPaths;

  /// Source path -> `samples/<file>` it was written as.
  final Map<String, String> entries;

  /// Copy of the replaced project, made when samples went missing.
  final String? backup;
}

class LoadedProject {
  const LoadedProject(this.doc, this.samplePaths, {this.placeholders = const {}, this.entries = const {}});
  final ProjectDocument doc;

  /// Sample key -> absolute file: extracted, the original of a missing sample
  /// that is back, or silence.
  final Map<String, String> samplePaths;

  /// Silent file standing in for a missing sample -> its original path.
  final Map<String, String> placeholders;

  /// Extracted file -> `samples/<file>` in the project.
  final Map<String, String> entries;
}

/// Where the samples of the session can be found again when their source file
/// is gone: every project written or opened holds copies.
class SampleSources {
  /// Source path -> copies (project file, entry), newest first.
  final _copies = <String, List<(String, String)>>{};
  final _placeholders = <String, String>{};

  /// Project path (lower case) -> samples it already marks as missing.
  final _missingIn = <String, Set<String>>{};

  void opened(String path, LoadedProject l) {
    _add(path, l.entries);
    _placeholders.addAll(l.placeholders);
    _missingIn[path.toLowerCase()] = l.placeholders.values.toSet();
  }

  void saved(String path, SaveResult r) {
    _add(path, r.entries);
    _missingIn[path.toLowerCase()] = r.missingPaths;
  }

  /// The missing sample that the silence in [path] stands in for.
  String? originalOf(String path) => _placeholders[path];

  void _add(String path, Map<String, String> entries) {
    for (final e in entries.entries) {
      final l = _copies.putIfAbsent(e.key, () => []);
      l.removeWhere((c) => c.$1 == path);
      l.insert(0, (path, e.value));
    }
  }
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

String _safeName(String name) => name.replaceAll(RegExp(r'[^\w.\- ()]'), '_');

/// Longest sample name, without the hash. Extracted samples are opened by the
/// engine and must fit in a 260-character path with the cache folder.
const _kMaxName = 60;

/// [name] cut to [max] characters, keeping its extension.
String _shortName(String name, [int max = _kMaxName]) {
  if (name.length <= max) return name;
  final ext = p.extension(name).length <= 8 ? p.extension(name) : '';
  return '${name.substring(0, max - ext.length).trimRight()}$ext';
}

/// `samples/<hash>_<name>` for a sample whose content has [hash]. An extracted
/// sample already carries that hash: it is not added again. Other names that
/// merely look like it are the user's and stay.
String _entryName(String hash, String name) {
  var n = _safeName(name);
  while (n.startsWith('${hash}_')) {
    n = n.substring(hash.length + 1);
  }
  return 'samples/${hash}_${_shortName(n)}';
}

/// `<hash>_` at the start of an entry, repeated by earlier versions on every
/// save.
final _hashPrefix = RegExp(r'^([0-9a-f]{8}_)\1*');

/// File to extract entry [name] to, unlike any in [taken] (lower case).
String _extractName(String name, Set<String> taken) {
  final m = _hashPrefix.firstMatch(name);
  final hash = m?.group(1) ?? '';
  final rest = m == null ? name : name.substring(m.end);
  var file = '$hash${_shortName(rest)}';
  for (var n = 2; !taken.add(file.toLowerCase()); n++) {
    final ext = p.extension(_shortName(rest));
    final stem = p.basenameWithoutExtension(_shortName(rest, _kMaxName - 6));
    file = '$hash$stem ($n)$ext';
  }
  return file;
}

final _extracted = RegExp(r'[\\/][0-9a-f]{40}[\\/]samples[\\/][0-9a-f]{8}_([^\\/]+)$');
final _besidePreset = RegExp(r'[\\/]Instrumentos[\\/][^\\/]+[\\/]Samples[\\/][0-9a-f]{8}_([^\\/]+)$');

/// [path] is a copy that an instrument preset keeps of its sample.
bool isPresetSample(String path) => _besidePreset.hasMatch(path);

/// File name of sample [path] as the user knows it: a sample extracted from a
/// project, or kept beside a preset, comes without the hash added there.
String sampleFileName(String path) =>
    (_extracted.firstMatch(path) ?? _besidePreset.firstMatch(path))?.group(1) ?? _baseName(path);

/// Writes [doc] (whose `samples` map key -> source path) to [path] as a zip:
/// `project.json` + `samples/<sha1-8>_<name>`. Zipping runs off the UI
/// isolate; the file appears atomically (see [writeFileAtomically]).
///
/// A sample whose source is unreadable is taken from the projects in
/// [sources]. With no copy there it stays in the project marked missing, and
/// the file it replaces is kept as `<path>.bak` unless that one already lacked
/// the sample too.
Future<SaveResult> writeMusianFile(String path, ProjectDocument doc, {SampleSources? sources}) async {
  late _Written w;
  String? backup;
  await writeFileAtomically(path, (tmp) async {
    w = await _writeOffThread(tmp, doc, {...?sources?._copies}, {...?sources?._placeholders});
  }, replace: (tmp, path) async {
    final known = sources?._missingIn[path.toLowerCase()] ?? const {};
    if (w.missing.values.any((m) => !known.contains(m)) && File(path).existsSync()) {
      backup = _backupName(path);
      await writeFileAtomically(backup!, (t) => File(path).copy(t));
    }
    try {
      await replaceFile(tmp, path);
    } catch (_) {
      try {
        if (backup != null) await File(backup!).delete();
      } on FileSystemException {
        // The original error matters more than a spare backup.
      }
      rethrow;
    }
  });
  final r = SaveResult(
    missing: {for (final m in w.missing.values) _baseName(m)}.toList(),
    missingPaths: w.missing.values.toSet(),
    entries: w.entries,
    backup: backup,
  );
  sources?.saved(path, r);
  return r;
}

/// `<path>.bak`, or `.bak2`, `.bak3`…: an older backup may hold samples too.
String _backupName(String path) {
  var name = '$path.bak';
  for (var n = 2; File(name).existsSync(); n++) {
    name = '$path.bak$n';
  }
  return name;
}

/// [missing]: sample key -> source path; [entries]: source path -> entry.
typedef _Written = ({Map<String, String> missing, Map<String, String> entries});

Future<_Written> _writeOffThread(String tmp, ProjectDocument doc,
        Map<String, List<(String, String)>> copies, Map<String, String> placeholders) =>
    Isolate.run(() => _write(tmp, doc, copies, placeholders));

/// Only asynchronous file calls here and in [_read]: a synchronous one keeps
/// this isolate from pausing for the garbage collector, which every isolate
/// then waits for. On a big project that froze the window for seconds. For the
/// same reason the package goes out sample by sample, never as one buffer.
Future<_Written> _write(String tmpPath, ProjectDocument doc, Map<String, List<(String, String)>> copies,
    Map<String, String> placeholders) async {
  final out = _ChunkOutput();
  final zip = ZipEncoder()..startEncode(out);
  final entryOf = <String, String>{}; // key -> "samples/<file>"
  final added = <String>{};
  final missing = <String, String>{};
  final entries = <String, String>{};
  final containers = <String, Archive?>{};

  /// The copy of [source] inside a project, checked against its name's hash.
  Future<(String, Uint8List)?> copyOf(String source) async {
    for (final (file, entry) in copies[source] ?? const <(String, String)>[]) {
      if (!containers.containsKey(file)) {
        try {
          containers[file] = ZipDecoder().decodeBytes(await File(file).readAsBytes());
        } catch (_) {
          containers[file] = null; // moved, replaced or damaged: try the next one
        }
      }
      final zip = containers[file];
      try {
        final bytes = zip?.findFile(entry)?.content;
        if (bytes == null) continue;
        final hash = _hash(bytes);
        if (_baseName(entry).startsWith('${hash}_')) return (_entryName(hash, _baseName(entry)), bytes);
      } catch (_) {
        // damaged entry
      }
    }
    return null;
  }

  final file = await File(tmpPath).open(mode: FileMode.writeOnly);
  try {
    for (final e in doc.samples.entries) {
      final source = placeholders[e.value] ?? e.value;
      String entry;
      Uint8List bytes;
      try {
        bytes = await File(source).readAsBytes();
        entry = _entryName(_hash(bytes), _baseName(source));
      } on FileSystemException {
        final copy = await copyOf(source);
        if (copy == null) {
          missing[e.key] = source;
          continue;
        }
        (entry, bytes) = copy;
      }
      entryOf[e.key] = entry;
      entries[source] = entry;
      if (added.add(entry)) {
        zip.add(ArchiveFile.bytes(entry, bytes));
        await out.drainTo(file);
      }
    }
    final written = doc.copyWith(samples: entryOf, missing: missing);
    zip
      ..add(ArchiveFile.bytes('project.json', utf8.encode(jsonEncode(written.toJson()))))
      ..endEncode();
    await out.drainTo(file);
    await file.flush();
  } finally {
    await file.close();
  }
  return (missing: missing, entries: entries);
}

/// Collects what the encoder writes until [drainTo] sends it to the file.
class _ChunkOutput extends OutputStream {
  _ChunkOutput() : super(byteOrder: ByteOrder.littleEndian);

  final _small = BytesBuilder();
  final _chunks = <Uint8List>[];
  int _length = 0;

  @override
  int get length => _length;

  @override
  void writeByte(int value) {
    _small.addByte(value);
    _length++;
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final n = length ?? bytes.length;
    _length += n;
    if (n < 4096) {
      _small.add(n == bytes.length ? bytes : bytes.sublist(0, n));
      return;
    }
    flush();
    _chunks.add(bytes is Uint8List ? Uint8List.sublistView(bytes, 0, n) : Uint8List.fromList(bytes.sublist(0, n)));
  }

  @override
  void writeStream(InputStream stream) => writeBytes(stream.toUint8List());

  @override
  void flush() {
    if (_small.isNotEmpty) _chunks.add(_small.takeBytes());
  }

  Future<void> drainTo(RandomAccessFile file) async {
    flush();
    for (final c in _chunks) {
      for (var at = 0; at < c.length; at += _piece) {
        await file.writeFrom(c, at, at + _piece < c.length ? at + _piece : c.length);
      }
    }
    _chunks.clear();
  }

  static const _piece = 1 << 20;

  @override
  void clear() => throw UnsupportedError('already written');

  @override
  Uint8List subset(int start, [int? end]) => throw UnsupportedError('already written');
}

/// Copies [samples] into [folder] as `<sha1-8>_<name>`, once per content, and
/// returns path -> name there, and the files it made. A missing sample's
/// stand-in comes with the original's path and is left out while that is
/// missing. One that cannot be copied throws, with nothing left behind.
/// Blocks: runs in an isolate.
Future<({Map<String, String> names, List<String> made})> copySamples(
    String folder, Map<String, String?> samples) async {
  final names = <String, String>{}, made = <String>[];
  try {
    final dir = await Directory(folder).create(recursive: true);
    for (final MapEntry(key: path, value: original) in samples.entries) {
      if (original != null && !_originalIsBack(original)) continue;
      final source = original ?? path, bytes = await File(source).readAsBytes();
      final hash = _hash(bytes);
      String? name;
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || !_baseName(f.path).startsWith('${hash}_')) continue;
        try {
          if (_hash(await f.readAsBytes()) == hash) name = _baseName(f.path); // else damaged
        } on FileSystemException {
          // Cannot be told: written again.
        }
      }
      if (name == null) {
        name = _baseName(_entryName(hash, _baseName(source)));
        final to = p.join(folder, name);
        await writeFileAtomically(to, (tmp) => File(tmp).writeAsBytes(bytes, flush: true));
        made.add(to);
      }
      names[path] = name;
    }
    return (names: names, made: made);
  } catch (_) {
    for (final f in made) {
      try {
        await deleteFile(f);
      } on FileSystemException {
        // The original error matters more than a stray copy.
      }
    }
    rethrow;
  }
}

String _hash(List<int> bytes) => sha1.convert(bytes).toString().substring(0, 8);

/// A missing sample's original is only looked for on a local drive: opening a
/// project must not reach out to a network path written in it.
bool _originalIsBack(String path) => RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) && looksLikeAudio(path);

/// Silence as long as [doc]'s clips of sample [key] need (16-bit mono, 8 kHz).
Uint8List _silenceFor(ProjectDocument doc, String key) {
  const rate = 8000, maxSeconds = 30 * 60;
  var seconds = 0.1;
  for (final t in doc.tracks) {
    for (final c in t.clips) {
      if (c.isPattern || c.isAutomation || c.sample != key || doc.sampleRate <= 0) continue;
      final stretch = doc.stretch && c.originalBpm > 0 ? c.originalBpm / doc.bpm : 1.0;
      final s = (c.offset + c.length) / doc.sampleRate / stretch;
      if (s.isFinite && s > seconds) seconds = s;
    }
  }
  final data = ((seconds > maxSeconds ? maxSeconds : seconds) * rate).ceil() * 2 + 16;
  final b = ByteData(44 + data);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + data, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, data, Endian.little);
  return b.buffer.asUint8List();
}

/// Opens [path], extracts its samples to `cacheRoot/<sha1 of path, mtime and app>/samples/`
/// and returns the parsed document. Throws [FormatException],
/// [UnsupportedProjectVersion] or an IO/archive error; nothing is left in
/// [cacheRoot] on failure. [cache] marks the folder as in use before it is
/// made and keeps it apart from other apps'.
Future<LoadedProject> readMusianFile(String path,
    {required Directory cacheRoot, SampleCache? cache}) async {
  final file = File(path);
  final stamp = file.statSync().modified.toIso8601String();
  final id = sha1.convert(utf8.encode('$path|$stamp|${cache?.owner ?? ''}')).toString();
  cache?.claim(cacheRoot, id);
  final finalDir = Directory('${cacheRoot.path}${Platform.pathSeparator}$id');
  final partDir = Directory('${finalDir.path}.part');

  try {
    if (partDir.existsSync()) await partDir.delete(recursive: true);
    final r = await Isolate.run(() => _read(path, partDir.path));
    final doc = ProjectDocument.fromJson(jsonDecode(r.json) as Map);
    // Validate everything inside the .part dir before touching finalDir.
    final partSamples = p.join(partDir.path, 'samples');
    final rel = <String, String>{}; // key -> extracted file
    for (final e in doc.samples.entries) {
      final m = _sampleValue.firstMatch(e.value);
      final name = m?.group(1);
      if (name == null || name == '.' || name == '..') {
        throw FormatException('bad sample path "${e.value}"');
      }
      final file = r.files[name];
      if (file == null) throw FormatException('missing sample ${e.value}');
      final full = p.join(partSamples, file);
      if (!p.isWithin(partSamples, full)) {
        throw FormatException('bad sample path "${e.value}"');
      }
      if (!File(full).existsSync()) throw FormatException('missing sample ${e.value}');
      rel[e.key] = file;
    }
    final found = <String, String>{}; // missing key -> original, readable again
    final silent = <String, String>{}; // missing key -> silence, relative
    for (final (i, e) in doc.missing.entries.indexed) {
      if (doc.samples.containsKey(e.key)) continue;
      if (_originalIsBack(e.value)) {
        found[e.key] = e.value;
        continue;
      }
      final name = p.join('missing', '$i', '${_shortName(_safeName(_baseName(e.value)))}.wav');
      final file = await File(p.join(partDir.path, name)).create(recursive: true);
      await file.writeAsBytes(_silenceFor(doc, e.key));
      silent[e.key] = name;
    }
    if (finalDir.existsSync()) await finalDir.delete(recursive: true);
    partDir.renameSync(finalDir.path);
    String extracted(String name) => p.join(finalDir.path, 'samples', name);
    return LoadedProject(
      doc,
      {
        for (final e in rel.entries) e.key: extracted(e.value),
        ...found,
        for (final e in silent.entries) e.key: p.join(finalDir.path, e.value),
      },
      placeholders: {for (final e in silent.entries) p.join(finalDir.path, e.value): doc.missing[e.key]!},
      entries: {for (final e in rel.entries) extracted(e.value): doc.samples[e.key]!},
    );
  } on FormatException {
    rethrow;
  } on UnsupportedProjectVersion {
    rethrow;
  } catch (e) {
    // Archive/IO errors from a damaged file surface as one error type.
    throw FormatException('cannot read project: $e');
  } finally {
    if (partDir.existsSync()) await partDir.delete(recursive: true);
  }
}

/// `samples/<name>`: one segment of safe characters (no separators, colon, `..`).
final _sampleValue = RegExp(r'^samples/([\w.\- ()]+)$');

/// [files]: entry name -> name it was extracted to.
Future<({String json, Map<String, String> files})> _read(String path, String partPath) async {
  final archive = ZipDecoder().decodeBytes(await File(path).readAsBytes(), verify: true);
  final pj = archive.findFile('project.json');
  if (pj == null) throw const FormatException('project.json missing');
  final json = utf8.decode(pj.content);
  final samples = Directory('$partPath${Platform.pathSeparator}samples')
    ..createSync(recursive: true);
  final files = <String, String>{};
  final taken = <String>{};
  for (final f in archive) {
    if (!f.isFile || !f.name.startsWith('samples/')) continue;
    // Only the last path segment is used: no zip-slip.
    final name = _baseName(f.name);
    if (name.isEmpty || name == '.' || name == '..' || name != _safeName(name)) continue;
    final to = files.putIfAbsent(name, () => _extractName(name, taken));
    await File('${samples.path}${Platform.pathSeparator}$to').writeAsBytes(f.content, flush: true);
  }
  return (json: json, files: files);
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
