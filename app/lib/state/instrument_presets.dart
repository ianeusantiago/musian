import 'package:flutter/foundation.dart';

import '../engine/engine_api.dart' show MusianLoadException;
import 'channel_rack.dart';
import 'instruments.dart';
import 'preset_store.dart';
import 'synth.dart';

/// Type of the presets of [c]'s instrument; null when it has none.
String? instrumentPresetType(ChannelModel c) => c.isSynth ? kSynthType : c.instrument?.type;

/// What a preset of [c]'s instrument stores: the params and, with their
/// samples as paths, the pads.
Map<String, Object?> instrumentPresetData(ChannelModel c) =>
    c.isSynth ? {'params': c.synthParams} : exportInstrument(c);

/// A factory or saved preset for channel [channel].
class InstrumentPresetStep {
  const InstrumentPresetStep(this.id, this.name, this.isNow, this.load);
  final String id, name;

  /// The channel is set to it now.
  final bool Function(ChannelModel c) isNow;

  /// One undo step; false when it cannot be opened.
  final Future<bool> Function(ChannelRack rack, int channel) load;
}

/// Presets of the instrument of [c], in the order of the arrows: the factory's,
/// then the [saved] ones.
List<InstrumentPresetStep> instrumentPresetSteps(ChannelModel c, List<Preset> saved) {
  final spec = c.instrument;
  return [
    if (spec == null)
      for (final MapEntry(key: name, value: params) in kSynthPresets.entries)
        InstrumentPresetStep(name, name, (c) => listEquals(c.synthParams, params),
            (rack, id) async => rack.loadSynthPreset(id, name))
    else
      for (final MapEntry(key: name, value: patch) in spec.presets.entries)
        InstrumentPresetStep(
            name,
            name,
            (c) => _holds(c, patch) && c.pads.every((p) => !p.hasSamples),
            (rack, id) => rack.applyInstrumentPreset(id, name)),
    for (final x in saved)
      InstrumentPresetStep(x.path, x.name, (c) => _isPreset(c, x), (rack, id) => openPresetIn(rack, x, id)),
  ];
}

bool _holds(ChannelModel c, InstrumentPatch p) =>
    p.params.entries.every((e) => c.instrumentParams.elementAtOrNull(e.key) == e.value) &&
    p.pads.entries.every((e) => c.pads.elementAtOrNull(e.key) == e.value);

bool _isPreset(ChannelModel c, Preset x) {
  if (x.type != instrumentPresetType(c)) return false;
  try {
    return c.isSynth
        ? listEquals(c.synthParams, normalisedSynthParams(x.params))
        : _holds(c, importInstrument(c.instrument!, x.data));
  } on FormatException {
    return false;
  }
}

/// Opens saved preset [x] in channel [id], one undo step; false when it cannot.
Future<bool> openPresetIn(ChannelRack rack, Preset x, int id) async {
  try {
    return await rack.openInstrumentPreset(x.type, x.data, channel: id) > 0;
  } on MusianLoadException {
    return false;
  } on FormatException {
    return false;
  }
}
