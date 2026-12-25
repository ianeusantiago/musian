import 'package:musian/state/preset_store.dart';

/// Presets in memory: widget tests do no real I/O.
class MemPresetStore extends PresetStore {
  MemPresetStore() : super(() async => '');
  final files = <String, Preset>{};
  bool refuseSamples = false;
  @override
  Future<List<Preset>> list(PresetKind kind, String type) async => [
        for (final x in files.values) if (x.kind == kind && x.type == type) x,
      ]..sort((a, b) => a.name.compareTo(b.name));
  @override
  Future<Preset?> load(String path) async => files[path];

  @override
  Future<PresetSave> save(PresetKind kind, String type, String name, Map<String, Object?> data,
      {bool replace = false}) async {
    if (refuseSamples) return PresetSave.sampleFailed;
    final path = '$type/$name.musianpreset';
    if (files.containsKey(path) && !replace) return PresetSave.exists;
    files[path] = Preset(path: path, kind: kind, type: type, data: {'params': const <double>[], ...data});
    return PresetSave.saved;
  }

  @override
  Future<bool> delete(String path) async => files.remove(path) != null;
}
