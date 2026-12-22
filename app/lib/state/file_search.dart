import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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
        case final SendPort p:
          _out = p;
          _waiting.forEach(p.send);
          _waiting.clear();
          if (_disposed) p.send(null);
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
  final names = _Names(() => out.send('changed'));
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

class _Names {
  _Names(this.changed);
  final void Function() changed;
  static const _max = 1000000;

  var _paths = <String>[], _folded = <String>[];

  /// The read in progress; it takes the place of the above when done, or at
  /// once when there is nothing to keep.
  int _run = 0, _left = 0;
  final _clock = Stopwatch()..start();

  void read(List<String> folders) {
    final run = ++_run;
    final paths = <String>[], folded = <String>[];
    final seen = <String>{};
    final first = _paths.isEmpty;
    void use() {
      _paths = paths;
      _folded = folded;
    }

    if (first) use();
    _left = folders.length;
    if (folders.isEmpty) {
      use();
      changed();
      return;
    }
    for (final f in folders) {
      _walk(f, run, seen, paths, folded, tell: first).whenComplete(() {
        if (run != _run) return;
        if (--_left == 0) use();
        changed();
      });
    }
  }

  Future<void> _walk(String root, int run, Set<String> seen, List<String> paths, List<String> folded,
      {required bool tell}) async {
    final todo = [root];
    while (todo.isNotEmpty) {
      final dir = todo.removeLast();
      // A folder inside another one of the list counts once. Links are not
      // followed: no loops.
      if (!seen.add(dir.toLowerCase())) continue;
      try {
        await for (final e in Directory(dir).list(followLinks: false)) {
          if (run != _run || paths.length >= _max) return;
          if (e is Directory) {
            todo.add(e.path);
          } else if (e is File && isBrowserFile(e.path)) {
            paths.add(e.path);
            folded.add(foldName(fileName(e.path)));
          }
        }
      } on FileSystemException {
        // No access, or gone: the others still count.
      }
      if (tell && _clock.elapsedMilliseconds > 250) {
        _clock.reset();
        changed();
      }
    }
  }

  SearchHits find(String query, int limit) {
    final words = searchWords(query);
    if (words.isEmpty) return (paths: const [], total: 0, reading: _left > 0);
    final starts = <int>[], rest = <int>[];
    var total = 0;
    for (var i = 0; i < _folded.length; i++) {
      final n = _folded[i];
      if (!matchesWords(n, words)) continue;
      total++;
      final to = n.startsWith(words.first) ? starts : rest;
      if (to.length < limit) to.add(i);
    }
    int byName(int a, int b) => _folded[a].compareTo(_folded[b]);
    starts.sort(byName);
    rest.sort(byName);
    return (
      paths: [for (final i in starts.followedBy(rest).take(limit)) _paths[i]],
      total: total,
      reading: _left > 0,
    );
  }
}
