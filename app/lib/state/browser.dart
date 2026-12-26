import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../project/musian_file.dart' show sampleFileName;
import '../theme/settings.dart';
import 'app_settings.dart';
import 'automation.dart';
import 'autosave.dart';
import 'channel_rack.dart';
import 'file_search.dart';
import 'history.dart';
import 'history_labels.dart';
import 'mixer.dart';
import 'patterns.dart';
import 'plugin_catalog.dart';
import 'preset_store.dart' show kPresetSamples;
import 'project_state.dart';
import 'sample_preview.dart' show kBrowserSettings;
import 'templates.dart';

typedef FolderPicker = Future<String?> Function();

final folderPickerProvider = Provider<FolderPicker>(
  (ref) =>
      () async => (await FilePicker.pickDirectory(
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      ))?.toFilePath(windows: true),
);

enum BrowserTab {
  all('Tudo'),
  project('Projeto'),
  plugins('Plugins'),
  library('Biblioteca'),
  favorites('Favoritos');

  const BrowserTab(this.label);
  final String label;
}

enum NodeKind {
  section,
  folder,
  sample,
  midi,
  project,

  /// An automatic copy: opens as a project without a file.
  copy,
  template,
  preset,
  pattern,
  channel,
  insert,
  effect,
  automation,
  history,
  plugin,
  addFolder,

  /// Text only ("Lendo…").
  info,
}

@immutable
class BrowserNode {
  const BrowserNode(this.id, this.kind, this.name,
      {this.depth = 0, this.open, this.path, this.ref, this.muted = false, this.current = false});

  /// Unique among the rows, stable between builds.
  final String id;
  final NodeKind kind;
  final String name;
  final int depth;

  /// Null: has no children.
  final bool? open;
  final String? path;

  /// What it stands for: a [PluginEntry], a [TemplateInfo], an id, `(insert,
  /// slot)` or, for the history, its depth.
  final Object? ref;
  final bool muted;

  /// The point where the history is now, the current pattern.
  final bool current;

  /// The key of its star and tags; null for what cannot have them.
  String? get favoriteKey => switch (kind) {
        NodeKind.sample ||
        NodeKind.midi ||
        NodeKind.project ||
        NodeKind.template ||
        NodeKind.copy ||
        NodeKind.preset ||
        NodeKind.folder =>
          path,
        NodeKind.plugin => '$kPluginKey${(ref as PluginEntry).id}',
        _ => null,
      };
}

const kPluginKey = 'plugin:';

/// One name inside a folder.
typedef FolderEntry = ({String name, String path, bool folder});

/// [failed]: gone or without permission.
typedef FolderListing = ({List<FolderEntry> entries, bool failed});
typedef FolderReader = Future<FolderListing> Function(String path);

final folderReaderProvider =
    Provider<FolderReader>((ref) => (path) => Isolate.run(() => readFolder(path)));

/// The automatic copies below the autosave folder, newest first.
final copiesReaderProvider =
    Provider<FolderReader>((ref) => (path) => Isolate.run(() => readCopies(path)));

/// The folders and the files the Browser knows in [path], by name. Links are
/// left out. Blocks: runs in an isolate.
FolderListing readFolder(String path) {
  try {
    final found = <(String, FolderEntry)>[];
    for (final e in Directory(path).listSync(followLinks: false)) {
      if (e is! Directory && !(e is File && isBrowserFile(e.path))) continue;
      final name = fileName(e.path);
      found.add((foldName(name), (name: name, path: e.path, folder: e is Directory)));
    }
    found.sort((a, b) => a.$2.folder != b.$2.folder ? (a.$2.folder ? -1 : 1) : a.$1.compareTo(b.$1));
    return (entries: [for (final f in found) f.$2], failed: false);
  } on FileSystemException {
    return (entries: const [], failed: true);
  }
}

String copyLabel(({String name, DateTime time}) c) => '${c.name} – ${formatCopyTime(c.time)}';

FolderListing readCopies(String path) {
  final found = <(DateTime, FolderEntry)>[];
  try {
    if (!Directory(path).existsSync()) return (entries: const [], failed: false);
    for (final session in Directory(path).listSync(followLinks: false).whereType<Directory>()) {
      try {
        for (final f in session.listSync(followLinks: false)) {
          if (parseCopyName(fileName(f.path)) case final c?) {
            found.add((c.time, (name: copyLabel(c), path: f.path, folder: false)));
          }
        }
      } on FileSystemException {
        // Removed meanwhile.
      }
    }
  } on FileSystemException {
    return (entries: const [], failed: true);
  }
  found.sort((a, b) => b.$1.compareTo(a.$1));
  return (entries: [for (final f in found) f.$2], failed: false);
}

/// The user's Documents folder.
final documentsRootProvider =
    Provider<Future<Directory> Function()>((ref) => getApplicationDocumentsDirectory);

/// What a project file is, by where it lies. A template or an automatic copy
/// never opens as the project of that file: saving would write over it.
enum ProjectPlace { project, template, copy }

final _windows = p.Context(style: p.Style.windows);

/// [templates], [copies]: null while not known; a copy is then told by its name.
ProjectPlace projectPlace(String path, {String? templates, String? copies}) {
  if (templates != null && _windows.isWithin(templates, path)) return ProjectPlace.template;
  if (copies == null ? parseCopyName(fileName(path)) != null : _windows.isWithin(copies, path)) {
    return ProjectPlace.copy;
  }
  return ProjectPlace.project;
}

TemplateInfo templateAt(String path) =>
    TemplateInfo(name: p.basenameWithoutExtension(fileName(path)), path: path);

String _copiesIn(String data) => p.join(data, 'autosave');
String _templatesIn(String data) => p.join(data, 'templates');

/// The folders of the app itself.
typedef MusianFolders = ({String presets, String recordings, String projects, String copies, String templates});

/// `<Documents>/Musian/Presets/<Efeitos|Instrumentos|Mixer>/<type>/<name>.musianpreset`
/// and its neighbours; null while asked for, or without such folders.
class MusianFoldersNotifier extends Notifier<MusianFolders?> {
  @override
  MusianFolders? build() {
    ref.listen(settingsProvider.select((s) => (s.presetsFolder, s.takesFolder, s.projectsFolder)), (_, _) => _place());
    _begin();
    return null;
  }

  /// Where they are without a choice of the user's.
  MusianFolders? _defaults;
  MusianFolders? get defaults => _defaults;

  MusianFolders? _place() {
    final d = _defaults;
    if (d == null) return null;
    final s = ref.read(settingsProvider);
    return state = (
      presets: s.presetsFolder ?? d.presets,
      recordings: s.takesFolder ?? d.recordings,
      projects: s.projectsFolder ?? d.projects,
      copies: d.copies,
      templates: d.templates,
    );
  }

  Future<MusianFolders?>? _finding;
  Future<MusianFolders?> _begin() => _finding ??= _find().whenComplete(() => _finding = null);

  /// The folders once known; null when they cannot be found (the next call
  /// asks again).
  Future<MusianFolders?> find() async {
    if (state == null) await _begin();
    return ref.mounted ? state : null;
  }

  /// What opening the project file at [path] means. Does not wait for the
  /// Documents folder.
  Future<ProjectPlace> placeOf(String path) async {
    String? data;
    try {
      data = (await ref.read(appDataRootProvider)()).path;
    } catch (_) {
      // No data folder: no templates or copies in it.
    }
    return data == null
        ? projectPlace(path)
        : projectPlace(path, templates: _templatesIn(data), copies: _copiesIn(data));
  }

  Future<MusianFolders?> _find() async {
    try {
      final docs = p.join((await ref.read(documentsRootProvider)()).path, 'Musian');
      final data = (await ref.read(appDataRootProvider)()).path;
      if (!ref.mounted) return null;
      _defaults = (
        presets: p.join(docs, 'Presets'),
        recordings: p.join(docs, 'Gravações'),
        projects: p.join(docs, 'Projetos'),
        copies: _copiesIn(data),
        templates: _templatesIn(data),
      );
      return _place();
    } catch (_) {
      return null; // the sections say the folder is not available
    }
  }
}

final musianFoldersProvider =
    NotifierProvider<MusianFoldersNotifier, MusianFolders?>(MusianFoldersNotifier.new);

@immutable
class BrowserState {
  const BrowserState({
    this.tab = BrowserTab.all,
    this.query = '',
    this.open = const {'project', 'packs'},
    this.folders = const {},
    this.hits,
  });

  final BrowserTab tab;
  final String query;

  /// Ids of the open nodes.
  final Set<String> open;

  /// Folder contents by path, as last read; null while read the first time.
  final Map<String, FolderListing?> folders;

  /// Files found for [query]; null while asked for.
  final SearchHits? hits;

  bool get searching => query.trim().isNotEmpty;

  BrowserState copyWith({
    BrowserTab? tab,
    String? query,
    Set<String>? open,
    Map<String, FolderListing?>? folders,
    SearchHits? Function()? hits,
  }) =>
      BrowserState(
        tab: tab ?? this.tab,
        query: query ?? this.query,
        open: open ?? this.open,
        folders: folders ?? this.folders,
        hits: hits == null ? this.hits : hits(),
      );
}

/// The tree of the Browser. Folders are read in another isolate when opened
/// (what was read before shows meanwhile).
class Browser extends Notifier<BrowserState> {
  StreamSubscription<void>? _more;
  Stopwatch? _sinceRead;
  int _asked = 0;

  @override
  BrowserState build() {
    ref.onDispose(() => _more?.cancel());
    ref.listen(browserPacksProvider, (_, _) => _sinceRead = null);
    ref.listen(musianFoldersProvider, (_, f) {
      _sinceRead = null;
      if (f == null) return;
      // Sections opened before their folder was known.
      for (final (id, path) in [
        ('presets', f.presets),
        ('recordings', f.recordings),
        ('projects', f.projects),
        ('copies', f.copies),
      ]) {
        if (state.open.contains(id)) readPath(path, copies: id == 'copies');
      }
    });
    return const BrowserState();
  }

  AppSettingsStore get _settings => ref.read(appSettingsProvider.notifier);

  void setTab(BrowserTab t) => state = state.copyWith(tab: t);

  // ---- folders ----

  void toggle(BrowserNode n) => n.open == null ? null : setOpen(n, !n.open!);

  void setOpen(BrowserNode n, bool open) {
    if (n.open == null) return;
    state = state.copyWith(open: open ? {...state.open, n.id} : ({...state.open}..remove(n.id)));
    if (open && n.path != null) refresh(n);
  }

  /// Reads the folder of [n] again.
  Future<void> refresh(BrowserNode n) => readPath(n.path!, copies: n.id == 'copies');

  /// One read of a folder at a time: a drive that does not answer holds one
  /// isolate, however often it is opened.
  final _reading = <String, Future<void>>{};

  Future<void> readPath(String path, {bool copies = false}) =>
      _reading[path] ??= _readPath(path, copies).whenComplete(() {
        _reading.remove(path);
      });

  Future<void> _readPath(String path, bool copies) async {
    if (!state.folders.containsKey(path)) {
      state = state.copyWith(folders: {...state.folders, path: null});
    }
    FolderListing got;
    try {
      got = await ref.read(copies ? copiesReaderProvider : folderReaderProvider)(path);
    } catch (_) {
      got = (entries: const [], failed: true);
    }
    if (ref.mounted) state = state.copyWith(folders: {...state.folders, path: got});
  }

  /// A file in [dir] was written, renamed or deleted: [dir] and the folders
  /// it is in are read again where they were read before, and so is the search.
  Future<void> folderChanged(String dir) async {
    _sinceRead = null;
    if (state.searching) setQuery(state.query);
    await Future.wait([
      for (final path in state.folders.keys)
        if (p.equals(path, dir) || p.isWithin(path, dir)) _readAgain(path),
    ]);
  }

  /// A read under way may have missed the change: one more after it.
  Future<void> _readAgain(String path) async {
    await _reading[path];
    if (ref.mounted) await readPath(path);
  }

  // ---- the user's folders ----

  Future<void> addPack() async {
    final dir = await ref.read(folderPickerProvider)();
    if (dir == null || !ref.mounted) return;
    final packs = ref.read(browserPacksProvider);
    if (!packs.any((x) => p.equals(x, dir))) _settings.addItem(kBrowserSettings, 'packs', dir);
    state = state.copyWith(open: {...state.open, 'packs', 'packs|$dir'});
    await readPath(dir);
  }

  void removePack(String dir) => _settings.removeItem(kBrowserSettings, 'packs', dir);

  // ---- stars and tags ----

  void toggleFavorite(String key) {
    ref.read(browserFavoritesProvider).contains(key)
        ? _settings.removeItem(kBrowserSettings, 'favorites', key)
        : _settings.addItem(kBrowserSettings, 'favorites', key);
  }

  /// [tags]: separated by commas; none removes the entry.
  void setTags(String key, String tags) {
    final list = {
      for (final t in tags.split(',')) if (t.trim().isNotEmpty) t.trim(),
    }.toList();
    _settings.setEntry(kBrowserSettings, 'tags', key, list.isEmpty ? null : list);
  }

  // ---- search ----

  /// Folders whose names are searched. The automatic copies are not: each has
  /// the name of its project.
  List<String> _searched() {
    final f = ref.read(musianFoldersProvider);
    return [
      ...ref.read(browserPacksProvider),
      if (f != null) ...[f.presets, f.recordings, f.projects, f.templates],
    ];
  }

  void setQuery(String q) {
    final was = state.searching;
    state = state.copyWith(query: q, hits: state.searching && q.trim().isNotEmpty ? null : () => null);
    if (!state.searching) return;
    final search = ref.read(fileSearchProvider);
    _more ??= search.changed.listen((_) => _find());
    // New files are found from the next search on.
    // (Folders still being read are not begun again.)
    if (_sinceRead == null || (!was && _sinceRead!.elapsed > const Duration(seconds: 30))) {
      _sinceRead = Stopwatch()..start();
      search.read(_searched());
    }
    _find();
  }

  Future<void> _find() async {
    if (!state.searching) return;
    final id = ++_asked;
    final hits = await ref.read(fileSearchProvider).find(state.query);
    if (ref.mounted && id == _asked && state.searching) state = state.copyWith(hits: () => hits);
  }
}

final browserProvider = NotifierProvider<Browser, BrowserState>(Browser.new);

/// Id of the selected row.
class BrowserSelection extends Notifier<String?> {
  @override
  String? build() => null;
  void select(String? id) => state = id;
}

final browserSelectionProvider = NotifierProvider<BrowserSelection, String?>(BrowserSelection.new);

List<String> _strings(Ref ref, String key) => ref
    .watch(appSettingsProvider.select((s) => _Same(s.strings(kBrowserSettings, key))))
    .list;

/// The user's folders, in order.
final browserPacksProvider = Provider<List<String>>((ref) => _strings(ref, 'packs'));

/// Starred paths and `plugin:<id>`s.
final browserFavoritesProvider = Provider<Set<String>>((ref) => _strings(ref, 'favorites').toSet());

/// Tags by path or `plugin:<id>`.
final browserTagsProvider = Provider<Map<String, List<String>>>((ref) {
  final raw = ref.watch(appSettingsProvider
      .select((s) => s.get<Map<String, Object?>>(kBrowserSettings, 'tags', const <String, Object?>{})));
  return {
    for (final e in raw.entries)
      if (e.value case final List<Object?> l) e.key: [for (final t in l) if (t is String) t],
  };
});

/// Equal when its strings are: a [Provider] rebuilds only when they change.
class _Same {
  const _Same(this.list);
  final List<String> list;
  @override
  bool operator ==(Object other) => other is _Same && listEquals(list, other.list);
  @override
  int get hashCode => Object.hashAll(list);
}

/// The rows of the tree or, while searching, what was found.
final browserRowsProvider = Provider<List<BrowserNode>>((ref) {
  final s = ref.watch(browserProvider);
  final rows = _Rows(ref, s);
  s.searching ? rows.found() : rows.tree();
  return rows.out;
});

class _Rows {
  _Rows(this.ref, this.s);
  final Ref ref;
  final BrowserState s;
  final out = <BrowserNode>[];

  void _info(String parent, String text, int depth) =>
      out.add(BrowserNode('$parent|?', NodeKind.info, text, depth: depth, muted: true));

  /// Adds a node with children; true when they show.
  bool _parent(String id, String name, int depth, {NodeKind kind = NodeKind.section, String? path, Object? ref}) {
    final open = s.open.contains(id);
    out.add(BrowserNode(id, kind, name, depth: depth, open: open, path: path, ref: ref));
    return open;
  }

  void tree() {
    switch (s.tab) {
      case BrowserTab.all:
        if (_parent('project', 'Projeto atual', 0)) _project(1);
        if (_parent('plugins', 'Plugins', 0)) _plugins(1);
        _library();
      case BrowserTab.project:
        _project(0);
      case BrowserTab.plugins:
        _plugins(0);
      case BrowserTab.library:
        _library();
      case BrowserTab.favorites:
        _favorites();
    }
  }

  // ---- project ----

  void _project(int d) {
    if (_parent('patterns', 'Patterns', d)) _patterns(d + 1);
    if (_parent('channels', 'Canais', d)) _channels(d + 1);
    if (_parent('effects', 'Efeitos', d)) _effects(d + 1);
    if (_parent('automations', 'Automações', d)) _automations(d + 1);
    if (_parent('samples', 'Samples', d)) _samples(d + 1);
    if (_parent('history', 'Histórico', d)) _history(d + 1);
  }

  void _patterns(int d) {
    ref.watch(patternsProvider.select((x) => _Same([for (final t in x.patterns) '${t.id}:${t.name}'])));
    final now = ref.watch(patternsProvider.select((x) => x.current));
    for (final t in ref.read(patternsProvider).patterns) {
      out.add(BrowserNode('pattern|${t.id}', NodeKind.pattern, t.name, depth: d, ref: t.id, current: t.id == now));
    }
  }

  static List<String> _padPaths(ChannelModel c) =>
      [for (final x in c.pads) for (final l in x.layers.nonNulls) l.path];

  List<ChannelModel> _rack() {
    ref.watch(channelRackProvider.select((x) => _Same([for (final c in x) '${c.id}:${c.path}:${c.name}:${_padPaths(c)}'])));
    return ref.read(channelRackProvider);
  }

  void _channels(int d) {
    final all = _rack();
    for (final c in all) {
      out.add(BrowserNode('channel|${c.id}', NodeKind.channel, c.name, depth: d, ref: c.id));
    }
    if (all.isEmpty) _info('channels', 'Nenhum canal', d);
  }

  void _effects(int d) {
    ref.watch(mixerProvider.select((x) => _Same([
          for (final m in x)
            if (m.slots.any((f) => !f.isEmpty)) '${m.index}:${m.name}:${[for (final f in m.slots) '${f.type}${f.name}']}',
        ])));
    var any = false;
    for (final m in ref.read(mixerProvider)) {
      if (m.slots.every((f) => f.isEmpty)) continue;
      any = true;
      if (!_parent('insert|${m.index}', m.name, d, kind: NodeKind.insert, ref: m.index)) continue;
      for (final (k, f) in m.slots.indexed) {
        if (f.isEmpty) continue;
        out.add(BrowserNode('fx|${m.index}|$k', NodeKind.effect, '${k + 1}  ${f.displayName}',
            depth: d + 1, ref: (m.index, k)));
      }
    }
    if (!any) _info('effects', 'Nenhum efeito', d);
  }

  void _automations(int d) {
    ref.watch(automationsProvider.select((x) => _Same([for (final a in x) '${a.id}:${a.name}'])));
    final all = ref.read(automationsProvider);
    for (final a in all) {
      out.add(BrowserNode('auto|${a.id}', NodeKind.automation, a.name, depth: d, ref: a.id));
    }
    if (all.isEmpty) _info('automations', 'Nenhuma automação', d);
  }

  List<String> _samplePaths() {
    final tracks = ref.watch(projectProvider.select((x) => x.tracks));
    return {
      for (final c in _rack()) ...[if (c.path.isNotEmpty) c.path, ..._padPaths(c)],
      for (final t in tracks)
        for (final c in t.clips) if (c.path.isNotEmpty) c.path,
    }.toList();
  }

  void _samples(int d) {
    final all = _samplePaths();
    for (final x in all) {
      out.add(BrowserNode('samples|$x', NodeKind.sample, sampleFileName(x), depth: d, path: x));
    }
    if (all.isEmpty) _info('samples', 'Nenhum sample', d);
  }

  void _history(int d) {
    ref.watch(historyProvider);
    final h = ref.read(historyProvider.notifier);
    final now = h.depth;
    out.add(BrowserNode('history|0', NodeKind.history, 'Início', depth: d, ref: 0, current: now == 0));
    for (final (i, l) in h.labels.indexed) {
      out.add(BrowserNode('history|${i + 1}', NodeKind.history, historyLabel(l),
          depth: d, ref: i + 1, current: now == i + 1, muted: i >= now));
    }
  }

  // ---- plugins ----

  void _plugins(int d) {
    final all = ref.watch(pluginCatalogProvider);
    for (final c in {for (final e in all) e.category}) {
      if (!_parent('plugins|$c', c, d)) continue;
      for (final e in all) {
        if (e.category == c) out.add(_plugin('plugins', e, d + 1));
      }
    }
  }

  BrowserNode _plugin(String parent, PluginEntry e, int d) =>
      BrowserNode('$parent|${e.id}', NodeKind.plugin, e.name, depth: d, ref: e);

  // ---- files ----

  void _library() {
    final f = ref.watch(musianFoldersProvider);
    void section(String id, String name, String? path, {String empty = 'Vazia'}) {
      if (!_parent(id, name, 0, path: path)) return;
      path == null ? _info(id, 'Pasta indisponível', 1) : _folder(id, path, 1, empty: empty, missing: empty);
    }

    section('presets', 'Presets', f?.presets, empty: 'Nenhum preset salvo');
    if (_parent('packs', 'Packs', 0)) {
      for (final x in ref.watch(browserPacksProvider)) {
        final id = 'packs|$x';
        final name = fileName(x);
        if (_parent(id, name.isEmpty ? x : name, 1, kind: NodeKind.folder, path: x)) _folder(id, x, 2);
      }
      out.add(const BrowserNode('packs|+', NodeKind.addFolder, 'Adicionar pasta…', depth: 1, muted: true));
    }
    section('recordings', 'Gravações', f?.recordings, empty: 'Nenhuma gravação');
    if (_parent('projects', 'Projetos', 0, path: f?.projects)) {
      final recent = ref.watch(settingsProvider.select((x) => x.recentProjects));
      for (final x in recent) {
        out.add(_file('recent|$x', x, 1));
      }
      if (f != null) {
        _folder('projects', f.projects, 1,
            empty: recent.isEmpty ? 'Nenhum projeto' : null, missing: recent.isEmpty ? 'Nenhum projeto' : null);
      }
    }
    if (_parent('templates', 'Modelos', 0)) {
      final all = ref.watch(templatesProvider);
      for (final t in all) {
        out.add(BrowserNode('template|${t.path}', NodeKind.template, t.name, depth: 1, path: t.path, ref: t));
      }
      if (all.isEmpty) _info('templates', 'Nenhum modelo salvo', 1);
    }
    section('copies', 'Cópias automáticas', f?.copies, empty: 'Nenhuma cópia');
  }

  /// The contents of [path] as last read. [missing]: said instead of an error,
  /// for folders the app makes when it needs them.
  void _folder(String parent, String path, int d, {String? empty = 'Vazia', String? missing = 'Sem acesso à pasta'}) {
    final got = s.folders[path];
    if (got == null) return _info(parent, 'Lendo…', d);
    bool hidden(FolderEntry e) => e.folder && _isPresetSamples(e.path);
    if (got.failed || got.entries.every(hidden)) {
      final text = got.failed ? missing : empty;
      if (text != null) _info(parent, text, d);
      return;
    }
    for (final e in got.entries) {
      if (!e.folder) break; // folders come first
      if (hidden(e)) continue;
      final id = '$parent|${e.path}';
      if (_parent(id, e.name, d, kind: NodeKind.folder, path: e.path)) _folder(id, e.path, d + 1);
    }
    // The files depend on nothing that changes with the rest of the tree: a
    // folder of 50,000 is made once.
    final place = (parent, d, ref.watch(musianFoldersProvider));
    final made = _files[got.entries];
    if (made != null && made.$1 == place) {
      out.addAll(made.$2);
      return;
    }
    final files = [
      for (final e in got.entries)
        if (!e.folder) _file('$parent|${e.path}', e.path, d, name: e.name, copy: parent == 'copies'),
    ];
    _files[got.entries] = (place, files);
    out.addAll(files);
  }

  /// The folder where the instrument presets of a type keep their samples.
  bool _isPresetSamples(String path) {
    if (fileName(path) != kPresetSamples) return false;
    final root = ref.watch(musianFoldersProvider)?.presets;
    return root != null && _windows.equals(_windows.dirname(_windows.dirname(_windows.dirname(path))), root);
  }

  /// By listing, the last nodes made of it.
  static final _files = Expando<((String, int, MusianFolders?), List<BrowserNode>)>();

  /// [name]: as listed (the copies come with theirs).
  BrowserNode _file(String id, String path, int d, {String? name, bool copy = false}) {
    final ext = fileExt(path);
    // Wherever it is met (search, stars, a pack, the recent ones), a template
    // or an automatic copy stays one.
    if (kProjectFileExt.contains(ext) && !copy) {
      final f = ref.watch(musianFoldersProvider);
      switch (projectPlace(path, templates: f?.templates, copies: f?.copies)) {
        case ProjectPlace.template:
          final t = templateAt(path);
          return BrowserNode(id, NodeKind.template, t.name, depth: d, path: path, ref: t);
        case ProjectPlace.copy:
          final c = parseCopyName(fileName(path));
          return BrowserNode(id, NodeKind.copy, c == null ? fileName(path) : copyLabel(c),
              depth: d, path: path);
        case ProjectPlace.project:
      }
    }
    final kind = copy
        ? NodeKind.copy
        : kAudioExt.contains(ext)
            ? NodeKind.sample
            : kMidiExt.contains(ext)
                ? NodeKind.midi
                : kPresetExt.contains(ext)
                    ? NodeKind.preset
                    : kProjectFileExt.contains(ext)
                        ? NodeKind.project
                        : NodeKind.folder;
    // A starred folder opens in place.
    if (kind == NodeKind.folder) {
      return BrowserNode(id, kind, name ?? fileName(path), depth: d, path: path, open: s.open.contains(id));
    }
    final shown = name ?? fileName(path);
    return BrowserNode(id, kind, kind == NodeKind.preset ? p.basenameWithoutExtension(shown) : shown,
        depth: d, path: path);
  }

  BrowserNode? _starred(String key) {
    if (!key.startsWith(kPluginKey)) return _file('fav|$key', key, 0);
    final id = key.substring(kPluginKey.length);
    final e = ref.watch(pluginCatalogProvider).where((e) => e.id == id).firstOrNull;
    return e == null ? null : _plugin('fav', e, 0);
  }

  void _favorites() {
    final all = ref.watch(browserFavoritesProvider);
    for (final key in all) {
      final n = _starred(key);
      if (n == null) continue;
      out.add(n);
      if (n.open ?? false) _folder(n.id, n.path!, 1);
    }
    if (out.isEmpty) _info('favorites', 'Clique na estrela de um item para guardá-lo aqui', 0);
  }

  // ---- search ----

  void found() {
    final words = searchWords(s.query);
    bool named(BrowserNode n) => matchesWords(foldName(n.name), words);
    final tab = s.tab;
    final tags = ref.watch(browserTagsProvider);
    bool tagged(String key) => tags[key]?.any((t) => matchesWords(foldName(t), words)) ?? false;
    final seen = <String>{};
    void add(BrowserNode n) {
      if (!seen.add(n.favoriteKey ?? n.path ?? n.id)) return;
      out.add(n);
      if (n.open ?? false) _folder(n.id, n.path!, 1);
    }

    if (tab == BrowserTab.favorites) {
      for (final key in ref.watch(browserFavoritesProvider)) {
        final n = _starred(key);
        if (n != null && (named(n) || tagged(key))) add(n);
      }
    } else {
      if (tab == BrowserTab.all || tab == BrowserTab.project) {
        final parts = _Rows(ref, s);
        parts
          .._patterns(0)
          .._channels(0)
          .._automations(0)
          .._samples(0);
        parts.out.where((n) => n.kind != NodeKind.info && named(n)).forEach(add);
      }
      if (tab == BrowserTab.all || tab == BrowserTab.plugins) {
        for (final e in ref.watch(pluginCatalogProvider)) {
          final n = _plugin('found', e, 0);
          if (named(n) || tagged(n.favoriteKey!)) add(n);
        }
      }
      if (tab == BrowserTab.all || tab == BrowserTab.library) {
        for (final key in tags.keys) {
          if (!key.startsWith(kPluginKey) && tagged(key)) add(_file('found|$key', key, 0));
        }
        final hits = s.hits;
        for (final x in hits?.paths ?? const <String>[]) {
          add(_file('found|$x', x, 0));
        }
        if (hits == null || hits.reading) {
          _info('found', 'Procurando…', 0);
        } else if (hits.total > hits.paths.length) {
          _info('found', 'Mostrando ${hits.paths.length} de ${hits.total}: continue digitando', 0);
        }
      }
    }
    if (out.isEmpty) _info('found', 'Nada encontrado', 0);
  }
}
