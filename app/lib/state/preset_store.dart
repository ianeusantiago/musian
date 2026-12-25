import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../engine/engine_api.dart' show MusianLoadException;
import '../project/document.dart';
import '../project/musian_file.dart' show copySamples;
import '../project/safe_file.dart';
import 'browser.dart' show browserProvider, musianFoldersProvider;
import 'channel_rack.dart';
import 'effects.dart';
import 'history.dart';
import 'instruments.dart';
import 'mixer.dart';
import 'project_file.dart' show projectFileProvider;
import 'save_dialog.dart';

const kPresetExt = 'musianpreset';
const kPresetFormat = 1;

/// Folder beside the presets of a type with copies of the samples they use.
const kPresetSamples = 'Samples';

/// Kinds of preset, by the `kind` in their files; [folder] holds them.
enum PresetKind {
  effect('Efeitos'),
  instrument('Instrumentos'),
  mixer('Mixer');

  const PresetKind(this.folder);
  final String folder;
}

/// Type of the track presets (kind [PresetKind.mixer]).
const kInsertPresetType = 'insert';

/// Stable id of an effect type in presets.
String fxPresetType(int type) => 'fx$type';

/// One preset file. [data] is the whole file, already checked: `format`,
/// `kind`, `type`, `params` and what the kind adds; samples as absolute paths.
class Preset {
  const Preset({required this.path, required this.kind, required this.type, required this.data});
  final String path;
  final PresetKind kind;
  final String type;
  final Map<String, Object?> data;

  String get name => p.basenameWithoutExtension(path);
  List<double> get params => [for (final v in data['params']! as List) (v as num).toDouble()];
}

/// [sampleFailed]: a sample could not be copied, so nothing was written.
enum PresetSave { saved, exists, failed, sampleFailed }

/// Presets as files the user can copy around:
/// `<Documents>/Musian/Presets/<Efeitos|Instrumentos|Mixer>/<type name>/<name>.musianpreset`,
/// JSON `{"format":1,"kind":"effect|instrument|mixer","type":"<stable id>","params":[...],...}`.
/// Files that cannot be read, or are of another type, are skipped. The samples
/// of `pads` are copied to `Samples/<hash>_<name>` beside the preset, which
/// holds that relative path.
class PresetStore {
  PresetStore(this._root, {this.onChanged, this.originalOf});

  /// The `Presets` folder; throws a [FileSystemException] without one.
  final Future<String> Function() _root;

  /// Told the folder of a preset that was written, renamed or deleted.
  final void Function(String folder)? onChanged;

  /// The missing sample that a file stands in for; null when it is a real one.
  final String? Function(String path)? originalOf;

  /// Names of the type folders; a type without one uses its id.
  static final typeNames = <String, String>{
    kInsertPresetType: 'Insert',
    for (final t in kFxTypes) fxPresetType(t.id): t.name,
    kSynthType: kSynthChannelName,
    for (final s in kInstruments) s.type: s.name,
  };

  /// No preset is near this; anything bigger is not one.
  static const _maxBytes = 4 << 20;

  static const _reserved = r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])$';

  /// [name] as a file name, or null when nothing usable is left.
  static String? cleanName(String name) {
    var s = String.fromCharCodes(safeFileName(name).trim().runes.take(80));
    s = s.replaceFirst(RegExp(r'[. ]+$'), '').trimLeft();
    if (s.isEmpty) return null;
    final stem = s.split('.').first.trimRight();
    return RegExp(_reserved, caseSensitive: false).hasMatch(stem) ? '_$s' : s;
  }

  Future<Directory> folder(PresetKind kind, String type) async => Directory(p.join(
      await _root(), kind.folder, cleanName(typeNames[type] ?? type) ?? 'Outros'));

  /// Presets of [type], by name.
  Future<List<Preset>> list(PresetKind kind, String type) async {
    final out = <Preset>[];
    try {
      final dir = await folder(kind, type);
      if (!await dir.exists()) return out;
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || p.extension(f.path).toLowerCase() != '.$kPresetExt') continue;
        final x = await load(f.path);
        if (x != null && x.kind == kind && x.type == type) out.add(x);
      }
    } on FileSystemException {
      // No readable folder: what was found.
    }
    return out..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// The preset in [path]; null when it is not a preset this version reads.
  Future<Preset?> load(String path) async {
    try {
      final f = File(path);
      if (await f.length() > _maxBytes) return null;
      final m = jsonDecode(await f.readAsString());
      if (m is! Map) return null;
      final format = m['format'], type = m['type'], params = m['params'];
      final kind = PresetKind.values.where((k) => k.name == m['kind']).firstOrNull;
      if (format is! int || format < 1 || format > kPresetFormat || kind == null || type is! String) return null;
      if (params is! List || params.any((v) => v is! num)) return null;
      final dir = p.dirname(path);
      return Preset(path: path, kind: kind, type: type, data: _withSamples(m, (s) => _resolved(dir, s)));
    } catch (_) {
      return null; // gone, locked, not text, not JSON
    }
  }

  // ---- samples ----

  /// [data] with [f] of each sample path in `pads`. Damaged parts stay.
  static Map<String, Object?> _withSamples(Map data, String Function(String path) f) => {
        for (final e in data.entries)
          '${e.key}': e.key != 'pads' || e.value is! List
              ? e.value
              : [
                  for (final pad in e.value as List)
                    if (pad case {'layers': final List layers})
                      {
                        ...pad,
                        'layers': [
                          for (final l in layers)
                            if (l case {'sample': final String s}) {...l, 'sample': f(s)} else l,
                        ],
                      }
                    else
                      pad,
                ],
      };

  static Set<String> _samplesOf(Map data) {
    final out = <String>{};
    _withSamples(data, (s) {
      out.add(s);
      return s;
    });
    return out;
  }

  /// The file of sample [s] of a preset in [dir]: relative to it, or absolute
  /// (older presets, and samples that were missing).
  static String _resolved(String dir, String s) {
    if (p.isAbsolute(s)) return s;
    final file = p.normalize(p.join(dir, s));
    return p.isWithin(dir, file) ? file : s;
  }

  static final _copyName = RegExp(r'^[0-9a-f]{8}_[^\\/]+$');

  /// Hash in the name of a copied or extracted sample.
  static String? _hashOf(String path) =>
      _copyName.hasMatch(p.basename(path)) ? p.basename(path).substring(0, 8) : null;

  /// Sample -> its copy, of the presets saved in this session.
  final _copies = <String, String>{};

  /// The sample of a channel is the one of a preset, though the files differ.
  bool sameSample(String mine, String saved) =>
      mine == saved || _copies[mine] == saved || (_hashOf(mine) != null && _hashOf(mine) == _hashOf(saved));

  /// Samples the project took from presets: it may read them again (undo, a
  /// clone, saving), so they stay when their preset is deleted.
  final _taken = <String>{};
  void samplesTaken(Iterable<String> paths) => _taken.addAll(paths);

  /// Copies of the preset in [path], as names in its samples folder.
  Future<Set<String>> _copiesOf(String path) async {
    final dir = p.join(p.dirname(path), kPresetSamples);
    return {
      for (final s in _samplesOf((await load(path))?.data ?? const {}))
        if (p.equals(p.dirname(s), dir) && _copyName.hasMatch(p.basename(s))) p.basename(s),
    };
  }

  /// Deletes those of the copies [names] beside the presets in [dir] that no
  /// preset there uses.
  Future<void> _dropUnused(String dir, Set<String> names) async {
    final samples = p.join(dir, kPresetSamples);
    names = {for (final n in names) if (!_taken.any((t) => p.equals(t, p.join(samples, n)))) n};
    if (names.isEmpty) return;
    try {
      // Another folder behind a link is not ours.
      if (await FileSystemEntity.type(samples, followLinks: false) != FileSystemEntityType.directory) return;
      // Told by the hash in the text, so also those of a file that only a newer
      // version reads. One that cannot be read may use them all.
      await for (final f in Directory(dir).list(followLinks: false)) {
        if (!_isPreset(f.path) || f is! File) continue;
        final text = latin1.decode(await f.readAsBytes());
        names.removeWhere((n) => text.contains(n.substring(0, 9)));
      }
      for (final n in names) {
        await deleteFile(p.join(samples, n));
      }
      await Directory(samples).delete(); // only when empty
    } on FileSystemException {
      // A copy left over does no harm.
    }
  }

  /// Writing and deleting take turns: none drops a sample another one counts on.
  Future<void> _last = Future.value();
  Future<T> _inTurn<T>(Future<T> Function() work) {
    final r = _last.then((_) => work());
    _last = r.then<void>((_) {}, onError: (_) {});
    return r;
  }

  /// Writes [data] (`params` and what the kind adds) as [name], and copies of
  /// its samples. One that exists is only replaced with [replace].
  Future<PresetSave> save(PresetKind kind, String type, String name, Map<String, Object?> data,
          {bool replace = false}) =>
      _inTurn(() => _save(kind, type, name, data, replace));

  static Future<({Map<String, String> names, List<String> made})> _copy(String folder, Map<String, String?> samples) =>
      Isolate.run(() => copySamples(folder, samples));

  Future<PresetSave> _save(
      PresetKind kind, String type, String name, Map<String, Object?> data, bool replace) async {
    final clean = cleanName(name);
    if (clean == null) return PresetSave.failed;
    try {
      final dir = await folder(kind, type);
      final path = p.join(dir.path, '$clean.$kPresetExt');
      if (!replace && File(path).existsSync()) return PresetSave.exists;
      await dir.create(recursive: true);
      final from = {for (final s in _samplesOf(data)) s: originalOf?.call(s)};
      var copies = const <String, String>{}, made = const <String>[];
      if (from.isNotEmpty) {
        try {
          (names: copies, :made) = await _copy(p.join(dir.path, kPresetSamples), from);
        } catch (_) {
          return PresetSave.sampleFailed;
        }
      }
      final before = await _copiesOf(path);
      try {
        final text = const JsonEncoder.withIndent(' ').convert({
          'params': const <double>[],
          ..._withSamples(data, (s) => copies[s] == null ? from[s] ?? s : '$kPresetSamples/${copies[s]}'),
          'format': kPresetFormat, 'kind': kind.name, 'type': type, //
        });
        await writeFileAtomically(path, (tmp) => File(tmp).writeAsString(text, flush: true));
      } catch (_) {
        await _dropUnused(dir.path, {for (final f in made) p.basename(f)});
        rethrow;
      }
      copies.forEach((s, n) => _copies[s] = _resolved(dir.path, '$kPresetSamples/$n'));
      await _dropUnused(dir.path, before);
      onChanged?.call(dir.path);
      return PresetSave.saved;
    } catch (_) {
      return PresetSave.failed;
    }
  }

  /// Deletes the preset, and copies of samples that only it used.
  Future<bool> delete(String path) => _inTurn(() => _delete(path));

  Future<bool> _delete(String path) async {
    if (!_isPreset(path)) return false;
    try {
      final copies = await _copiesOf(path);
      await File(path).delete();
      await _dropUnused(p.dirname(path), copies);
      onChanged?.call(p.dirname(path));
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Its new path; null when the name is unusable or taken, or it failed.
  Future<String?> rename(String path, String name) => _inTurn(() => _rename(path, name));

  Future<String?> _rename(String path, String name) async {
    final clean = cleanName(name);
    if (clean == null || !_isPreset(path)) return null;
    final to = p.join(p.dirname(path), '$clean.$kPresetExt');
    if (to == path) return path;
    try {
      // Only the case changes: Windows says the new name exists, it is this file.
      if (to.toLowerCase() != path.toLowerCase() && File(to).existsSync()) return null;
      await File(path).rename(to);
      onChanged?.call(p.dirname(path));
      return to;
    } on FileSystemException {
      return null;
    }
  }

  static bool _isPreset(String path) => p.extension(path).toLowerCase() == '.$kPresetExt';
}

final presetStoreProvider = Provider<PresetStore>((ref) => PresetStore(
      () async =>
          (await ref.read(musianFoldersProvider.notifier).find())?.presets ??
          (throw const FileSystemException('No documents folder')),
      onChanged: (dir) => unawaited(ref.read(browserProvider.notifier).folderChanged(dir)),
      originalOf: (path) => ref.read(projectFileProvider.notifier).originalOf(path),
    ));

// ---- opening one (Browser, drops) ----

/// Opens the preset file as one undo step and returns what to tell the user.
/// An effect one goes to ([insert], [slot]), replacing what is there; without
/// a slot, to the first free one. A track one goes to [insert], an instrument
/// one to [channel] (null: a new channel). No [insert]: the selected one.
typedef PresetLoader = Future<String> Function(String path, {int? insert, int? slot, int? channel});

/// Opens an instrument preset in [channel] (null: a new one) and returns what to
/// tell the user.
typedef InstrumentPresetLoader = Future<String> Function(Preset preset, int? channel);

const _presetFailed = 'Não foi possível abrir este preset';

/// Why a preset did not open, when it could: an undo still loading refuses all.
String _refused(Ref ref) => ref.read(historyProvider.notifier).busy ? kUndoWaitHint : _presetFailed;

final instrumentPresetLoaderProvider = Provider<InstrumentPresetLoader>((ref) => (x, channel) async {
      if (x.type != kSynthType && instrumentOfType(x.type) == null) {
        return 'Este preset é de um instrumento que este Musian não tem';
      }
      try {
        final id = await ref.read(channelRackProvider.notifier).openInstrumentPreset(x.type, x.data, channel: channel);
        return id > 0 ? 'Preset: ${x.name}' : (ref.mounted ? _refused(ref) : _presetFailed);
      } on FormatException {
        return _presetFailed;
      } on MusianLoadException {
        return 'Um sample deste preset não foi encontrado ou não abre';
      }
    });

final presetLoaderProvider = Provider<PresetLoader>((ref) => (path, {insert, slot, channel}) async {
      final x = await ref.read(presetStoreProvider).load(path);
      if (x == null || !ref.mounted) return _presetFailed;
      if (x.kind == PresetKind.instrument) {
        return ref.read(instrumentPresetLoaderProvider)(x, channel);
      }
      final int i = insert ?? ref.read(selectedInsertProvider);
      final m = ref.read(mixerProvider)[i];
      final mixer = ref.read(mixerProvider.notifier);
      if (x.kind == PresetKind.mixer) {
        final sound = insertSoundOf(x);
        return sound != null && mixer.setSound(i, sound) ? '${x.name}: ${m.name}' : _refused(ref);
      }
      final type = kFxTypes.where((t) => fxPresetType(t.id) == x.type).firstOrNull;
      if (type == null) return 'Este preset é de um efeito que este Musian não tem';
      final k = slot ?? m.slots.indexWhere((s) => s.isEmpty);
      if (k < 0) return 'Sem slot livre em ${m.name}';
      final old = m.slots[k];
      final to = (old.type == type.id ? old : FxSlot.fresh(type.id)).withState(fxStateOf(x, type.id)!);
      // The same values already: nothing to undo.
      return to == old || mixer.putFx(i, k, to, 'Load preset') ? '${x.name}: ${m.name}, slot ${k + 1}' : _refused(ref);
    });

// ---- what the Mixer stores ----

Map<String, Object?> fxPresetData(FxState s) => {'params': s.params, 'mix': s.mix};

/// The state in an effect preset, fitted to effect [type]: missing or wrong
/// values are the defaults.
FxState? fxStateOf(Preset x, int type) => x.type != fxPresetType(type)
    ? null
    : slotFromDoc(FxDoc(slot: 0, type: type, params: x.params, mix: _num(x.data['mix'], 1)))?.state;

double _num(Object? v, double or) => v is num && v.isFinite ? v.toDouble() : or;

/// A track preset: `params` = volume, pan and width; `eq`, `fx` and `slotsOn`
/// as in a project.
Map<String, Object?> insertPresetData(InsertModel m) {
  final doc = InsertDoc(
    index: m.index,
    name: m.name,
    eq: [for (final b in m.eq) (b.freq, b.gain)],
    eqQ: [for (final b in m.eq) b.q],
    fx: [for (final (k, s) in m.slots.indexed) if (!s.isEmpty) slotDoc(k, s)],
  ).toJson();
  return {
    'params': [m.volume, m.pan, m.stereoSep],
    'eq': doc['eq'],
    'fx': doc['fx'] ?? const [],
    'slotsOn': m.slotsOn,
  };
}

/// Null when the preset is not one of a track. Unknown effects are left out.
InsertSound? insertSoundOf(Preset x) {
  if (x.kind != PresetKind.mixer || x.type != kInsertPresetType) return null;
  try {
    final d = InsertDoc.fromJson({'index': 0, 'name': '', 'eq': x.data['eq'], 'fx': x.data['fx']});
    final slots = [...kEmptySlots];
    for (final f in d.fx) {
      if (f.slot >= 0 && f.slot < kFxSlots) slots[f.slot] = slotFromDoc(f) ?? FxSlot.empty;
    }
    double at(int k, double or, double lo, double hi) =>
        k < x.params.length && x.params[k].isFinite ? x.params[k].clamp(lo, hi) : or;
    return (
      volume: at(0, kInsertDefaultVolume, 0, kInsertMaxVolume),
      pan: at(1, 0, -1, 1),
      stereoSep: at(2, 0, -1, 1),
      eq: [
        for (var b = 0; b < 3; b++)
          b < d.eq.length && d.eq[b].$1.isFinite && d.eq[b].$2.isFinite
              ? EqBand(d.eq[b].$1, d.eq[b].$2, d.eqQ[b])
              : kEqDefaults[b],
      ],
      slots: slots,
      slotsOn: x.data['slotsOn'] != false,
    );
  } on FormatException {
    return null;
  }
}
