import 'file_search.dart';
import 'plugin_catalog.dart';
import 'preset_store.dart' show PresetKind;

export 'preset_store.dart' show PresetKind, presetLoaderProvider;

/// What is dragged out of the Browser or the Plugin Picker. Each target takes
/// the kinds it knows; the deepest one that does gets the drop.
sealed class BrowserDrag {
  const BrowserDrag();
  String get name;
}

/// Rack: new channel. Sampler row: its sample. Playlist: audio clip.
class SampleDrag extends BrowserDrag {
  const SampleDrag(this.path);
  final String path;
  @override
  String get name => fileName(path);
}

/// Rack: instrument. Mixer slot: effect.
class PluginDrag extends BrowserDrag {
  const PluginDrag(this.plugin);
  final PluginEntry plugin;
  @override
  String get name => plugin.name;
}

/// Mixer slot: effect preset. Mixer strip: track or effect preset. Rack or channel row: instrument preset.
class PresetDrag extends BrowserDrag {
  const PresetDrag(this.path);
  final String path;

  /// From its folder: `Presets/<Efeitos|Instrumentos|Mixer>/…`.
  PresetKind? get kind => presetKind(path);

  @override
  String get name => fileName(path).replaceFirst(RegExp(r'\.musianpreset$', caseSensitive: false), '');
}

PresetKind? presetKind(String path) {
  final parts = path.split(RegExp(r'[\\/]'));
  final at = parts.lastIndexOf('Presets');
  if (at < 0 || at + 1 >= parts.length) return null;
  return PresetKind.values.where((k) => k.folder == parts[at + 1]).firstOrNull;
}
