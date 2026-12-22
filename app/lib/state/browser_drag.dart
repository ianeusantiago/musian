import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'file_search.dart';
import 'plugin_catalog.dart';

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

enum PresetKind { effect, instrument, mixer }

/// Mixer slot: effect preset. Rack or channel row: instrument preset.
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
  return switch (parts[at + 1]) {
    'Efeitos' => PresetKind.effect,
    'Instrumentos' => PresetKind.instrument,
    'Mixer' => PresetKind.mixer,
    _ => null,
  };
}

/// Loads a preset as one undo step: an effect one into ([insert], [slot]), an
/// instrument one into [channel] (null: a new channel); without a place, where
/// it fits (selected insert or channel). False when it could not.
typedef PresetLoader = Future<bool> Function(String path, {int? insert, int? slot, int? channel});

/// Null: presets are listed but cannot be loaded yet.
final presetLoaderProvider = Provider<PresetLoader?>((ref) => null);
