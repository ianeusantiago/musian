import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../engine/engine_api.dart' show MusianLoadException;
import '../project/document.dart';
import '../project/safe_file.dart';
import 'browser.dart' show browserProvider, musianFoldersProvider;
import 'channel_rack.dart';
import 'effects.dart';
import 'instruments.dart';
import 'mixer.dart';
import 'save_dialog.dart';

const kPresetExt = 'musianpreset';
const kPresetFormat = 1;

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
/// `kind`, `type`, `params` and what the kind adds.
class Preset {
  const Preset({required this.path, required this.kind, required this.type, required this.data});
  final String path;
  final PresetKind kind;
  final String type;
  final Map<String, Object?> data;

  String get name => p.basenameWithoutExtension(path);
  List<double> get params => [for (final v in data['params']! as List) (v as num).toDouble()];
}

enum PresetSave { saved, exists, failed }

/// Presets as files the user can copy around:
/// `<Documents>/Musian/Presets/<Efeitos|Instrumentos|Mixer>/<type name>/<name>.musianpreset`,
/// JSON `{"format":1,"kind":"effect|instrument|mixer","type":"<stable id>","params":[...],...}`.
/// Files that cannot be read, or are of another type, are skipped.
class PresetStore {
  PresetStore(this._root, {this.onChanged});

  /// The `Presets` folder; throws a [FileSystemException] without one.
  final Future<String> Function() _root;

  /// Told the folder of a preset that was written, renamed or deleted.
  final void Function(String folder)? onChanged;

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
      return Preset(path: path, kind: kind, type: type, data: Map<String, Object?>.from(m));
    } catch (_) {
      return null; // gone, locked, not text, not JSON
    }
  }

  /// Writes [data] (`params` and what the kind adds) as [name]. One that
  /// exists is only replaced with [replace].
  Future<PresetSave> save(PresetKind kind, String type, String name, Map<String, Object?> data,
      {bool replace = false}) async {
    final clean = cleanName(name);
    if (clean == null) return PresetSave.failed;
    try {
      final dir = await folder(kind, type);
      final path = p.join(dir.path, '$clean.$kPresetExt');
      if (!replace && File(path).existsSync()) return PresetSave.exists;
      await dir.create(recursive: true);
      final text = const JsonEncoder.withIndent(' ').convert(
          {'params': const <double>[], ...data, 'format': kPresetFormat, 'kind': kind.name, 'type': type});
      await writeFileAtomically(path, (tmp) => File(tmp).writeAsString(text, flush: true));
      onChanged?.call(dir.path);
      return PresetSave.saved;
    } catch (_) {
      return PresetSave.failed;
    }
  }

  Future<bool> delete(String path) async {
    if (!_isPreset(path)) return false;
    try {
      await File(path).delete();
      onChanged?.call(p.dirname(path));
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Its new path; null when the name is unusable or taken, or it failed.
  Future<String?> rename(String path, String name) async {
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

final instrumentPresetLoaderProvider = Provider<InstrumentPresetLoader>((ref) => (x, channel) async {
      if (x.type != kSynthType && instrumentOfType(x.type) == null) {
        return 'Este preset é de um instrumento que este Musian não tem';
      }
      try {
        final id = await ref.read(channelRackProvider.notifier).openInstrumentPreset(x.type, x.data, channel: channel);
        return id > 0 ? 'Preset: ${x.name}' : _presetFailed;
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
        return sound != null && mixer.setSound(i, sound) ? '${x.name}: ${m.name}' : _presetFailed;
      }
      final type = kFxTypes.where((t) => fxPresetType(t.id) == x.type).firstOrNull;
      if (type == null) return 'Este preset é de um efeito que este Musian não tem';
      final k = slot ?? m.slots.indexWhere((s) => s.isEmpty);
      if (k < 0) return 'Sem slot livre em ${m.name}';
      final old = m.slots[k];
      final to = (old.type == type.id ? old : FxSlot.fresh(type.id)).withState(fxStateOf(x, type.id)!);
      // The same values already: nothing to undo.
      return to == old || mixer.putFx(i, k, to, 'Load preset') ? '${x.name}: ${m.name}, slot ${k + 1}' : _presetFailed;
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
