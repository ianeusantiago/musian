import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../project/musian_file.dart' show isPresetSample;

const kSearchLimit = 500;

/// Files the Browser shows, by extension.
const kAudioExt = {'.wav', '.flac', '.mp3'};
const kMidiExt = {'.mid', '.midi'};
const kProjectFileExt = {'.musian'};
const kPresetExt = {'.musianpreset'};

String fileName(String path) => path.substring(path.lastIndexOf(RegExp(r'[\\/]')) + 1);

/// Lower case, with the dot; '' without one.
String fileExt(String path) {
  final n = fileName(path);
  final dot = n.lastIndexOf('.');
  return dot < 0 ? '' : n.substring(dot).toLowerCase();
}

bool isBrowserFile(String path) {
  final e = fileExt(path);
  return kAudioExt.contains(e) || kMidiExt.contains(e) || kProjectFileExt.contains(e) || kPresetExt.contains(e);
}

/// [s] without case and diacritics, for searching.
String foldName(String s) {
  final out = StringBuffer();
  for (final r in s.toLowerCase().runes) {
    if (r >= 0x300 && r <= 0x36f) continue; // combining marks
    final plain = r < 0xc0 ? null : _plain[r];
    plain == null ? out.writeCharCode(r) : out.write(plain);
  }
  return out.toString();
}

final _plain = <int, String>{
  for (final (plain, marked) in const [
    ('a', 'àáâãäåāăąǎ'),
    ('c', 'çćĉċč'),
    ('d', 'ďđ'),
    ('e', 'èéêëēĕėęě'),
    ('g', 'ĝğġģ'),
    ('h', 'ĥħ'),
    ('i', 'ìíîïĩīĭįıǐ'),
    ('j', 'ĵ'),
    ('k', 'ķ'),
    ('l', 'ĺļľŀł'),
    ('n', 'ñńņňŉ'),
    ('o', 'òóôõöøōŏőǒ'),
    ('r', 'ŕŗř'),
    ('s', 'śŝşšș'),
    ('t', 'ţťŧț'),
    ('u', 'ùúûüũūŭůűųǔ'),
    ('w', 'ŵ'),
    ('y', 'ýÿŷ'),
    ('z', 'źżž'),
    ('ss', 'ß'),
    ('ae', 'æ'),
    ('oe', 'œ'),
  ])
    for (final r in marked.runes) r: plain,
};

/// The words of a query, folded.
List<String> searchWords(String query) =>
    [for (final w in foldName(query).split(RegExp(r'\s+'))) if (w.isNotEmpty) w];

/// Every word is somewhere in [folded] (a [foldName]).
bool matchesWords(String folded, List<String> words) => words.every(folded.contains);

/// [paths]: at most the limit asked for; [total] matches in all. [reading]:
/// folders are still being read, more may come.
typedef SearchHits = ({List<String> paths, int total, bool reading});

/// Searches file names below folders. Never blocks the caller.
abstract interface class FileSearch {
  /// Reads [folders] (again); what was read before answers until it is done.
  void read(List<String> folders);
  Future<SearchHits> find(String query, {int limit = kSearchLimit});

  /// More names came in: ask again.
  Stream<void> get changed;
  void dispose();
}

final fileSearchProvider = Provider<FileSearch>((ref) {
  final s = IsolateFileSearch();
  ref.onDispose(s.dispose);
  return s;
});

/// The names live in another isolate, so neither 50,000 files nor their
/// matching cost the UI a frame; its reads are asynchronous, so a drive that
/// does not answer holds back neither the other folders nor the searches.
class IsolateFileSearch implements FileSearch {
  IsolateFileSearch() {
    _in.listen((m) {
      switch (m) {
        case final SendPort to:
          _out = to;
          _waiting.forEach(to.send);
          _waiting.clear();
          if (_disposed) to.send(null);
        case (final int id, final List<String> paths, final int total, final bool reading):
          _asked.remove(id)?.complete((paths: paths, total: total, reading: reading));
        case 'changed':
          if (!_disposed) _changed.add(null);
      }
    });
    Isolate.spawn(_searchMain, _in.sendPort, debugName: 'fileSearch').then((i) {
      _isolate = i;
      if (_disposed) i.kill();
    }, onError: (_) => _in.close());
  }

  final _in = ReceivePort();
  SendPort? _out;
  Isolate? _isolate;
  final _waiting = <Object>[];
  final _asked = <int, Completer<SearchHits>>{};
  final _changed = StreamController<void>.broadcast();
  int _id = 0;
  bool _disposed = false;

  void _send(Object m) => _out == null ? _waiting.add(m) : _out!.send(m);

  @override
  Stream<void> get changed => _changed.stream;

  @override
  void read(List<String> folders) => _send(List.of(folders));

  @override
  Future<SearchHits> find(String query, {int limit = kSearchLimit}) {
    final c = _asked[++_id] = Completer<SearchHits>();
    _send((_id, query, limit));
    return c.future;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _isolate?.kill();
    _in.close();
    _changed.close();
  }
}

void _searchMain(SendPort out) {
  final port = ReceivePort();
  final names = FileNames(() => out.send('changed'));
  port.listen((m) {
    switch (m) {
      case null:
        port.close();
      case final List<String> folders:
        names.read(folders);
      case (final int id, final String query, final int limit):
        final r = names.find(query, limit);
        out.send((id, r.paths, r.total, r.reading));
    }
  });
  out.send(port.sendPort);
}

/// The names below each folder, in the search isolate (visible for tests).
class FileNames {
  FileNames(this.changed, {Stream<FileSystemEntity> Function(String dir)? list}) : _list = list ?? _entries;
  final void Function() changed;
  final Stream<FileSystemEntity> Function(String dir) _list;
  static const _max = 1000000;

  static Stream<FileSystemEntity> _entries(String dir) => Directory(dir).list(followLinks: false);

  /// By folder. While one is read again its old names answer.
  final _done = <String, _Names>{};
  final _reading = <String, _Names>{};
  final _clock = Stopwatch()..start();

  static String _key(String dir) => p.windows.normalize(dir).toLowerCase();

  /// Reads [folders] again, except those still being read; forgets the others.
  void read(List<String> folders) {
    final all = {for (final f in folders) _key(f): f};
    // What is inside another one counts once.
    final want = {
      for (final e in all.entries)
        if (!all.keys.any((k) => k != e.key && p.windows.isWithin(k, e.key))) e.key: e.value,
    };
    _done.removeWhere((k, _) => !want.containsKey(k));
    _reading.removeWhere((k, _) => !want.containsKey(k));
    for (final MapEntry(:key, value: dir) in want.entries) {
      if (_reading.containsKey(key)) continue;
      final n = _reading[key] = _Names();
      _walk(dir, key, n).whenComplete(() {
        if (!identical(_reading[key], n)) return;
        _reading.remove(key);
        _done[key] = n;
        changed();
      });
    }
    changed();
  }

  Future<void> _walk(String root, String key, _Names n) async {
    final todo = [root];
    while (todo.isNotEmpty) {
      try {
        // Links are not followed: no loops.
        await for (final e in _list(todo.removeLast())) {
          if (!identical(_reading[key], n) || n.paths.length >= _max) return;
          if (e is Directory) {
            todo.add(e.path);
          } else if (e is File && isBrowserFile(e.path) && !isPresetSample(e.path)) {
            n.paths.add(e.path);
            n.folded.add(foldName(fileName(e.path)));
          }
        }
      } on FileSystemException {
        // No access, or gone: the others still count.
      }
      if (!_done.containsKey(key) && _clock.elapsedMilliseconds > 250) {
        _clock.reset();
        changed();
      }
    }
  }

  SearchHits find(String query, int limit) {
    final words = searchWords(query);
    final reading = _reading.isNotEmpty;
    if (words.isEmpty) return (paths: const [], total: 0, reading: reading);
    final starts = <(String, String)>[], rest = <(String, String)>[];
    var total = 0;
    for (final n in [..._done.values, for (final e in _reading.entries) if (!_done.containsKey(e.key)) e.value]) {
      for (var i = 0; i < n.folded.length; i++) {
        final name = n.folded[i];
        if (!matchesWords(name, words)) continue;
        total++;
        final to = name.startsWith(words.first) ? starts : rest;
        if (to.length < limit) to.add((name, n.paths[i]));
      }
    }
    int byName((String, String) a, (String, String) b) => a.$1.compareTo(b.$1);
    starts.sort(byName);
    rest.sort(byName);
    return (
      paths: [for (final x in starts.followedBy(rest).take(limit)) x.$2],
      total: total,
      reading: reading,
    );
  }
}

class _Names {
  final paths = <String>[], folded = <String>[];
}
