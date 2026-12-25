import 'package:flutter/foundation.dart';

import '../engine/engine_api.dart' show MusianLoadException;
import 'channel_rack.dart';
import 'instruments.dart';
import 'preset_store.dart';
import 'synth.dart';

/// Type of the presets of [c]'s instrument; null when it has none.
String? instrumentPresetType(ChannelModel c) => c.isSynth ? kSynthType : c.instrument?.type;

/// What a preset of [c]'s instrument stores: the params and the samples of the
/// pads, as paths. Where the pads go in the Mixer is the project's.
Map<String, Object?> instrumentPresetData(ChannelModel c) =>
    c.isSynth ? {'params': c.synthParams} : exportInstrument(c.copyWith(pads: [for (final p in c.pads) p.withInsert(-1)]));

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
/// then the [saved] ones. [sameSample]: [PresetStore.sameSample].
List<InstrumentPresetStep> instrumentPresetSteps(ChannelModel c, List<Preset> saved,
    {required bool Function(String mine, String saved) sameSample}) {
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
      InstrumentPresetStep(x.path, x.name, (c) => _isPreset(c, x, sameSample), (rack, id) => openPresetIn(rack, x, id)),
  ];
}

bool _holds(ChannelModel c, InstrumentPatch p) =>
    p.params.entries.every((e) => c.instrumentParams.elementAtOrNull(e.key) == e.value) &&
    p.pads.entries.every((e) => c.pads.elementAtOrNull(e.key) == e.value);

/// [a] plays what the saved pad [b] does.
bool _samePad(PadModel a, PadModel b, bool Function(String, String) sameSample) => [
      for (var k = 0; k < kPadLayers; k++)
        switch ((a.layers[k], b.layers[k])) {
          (null, null) => true,
          (final l?, final m?) => l.lo == m.lo && l.hi == m.hi && sameSample(l.path, m.path),
          _ => false,
        },
    ].every((same) => same);

bool _isPreset(ChannelModel c, Preset x, bool Function(String, String) sameSample) {
  if (x.type != instrumentPresetType(c)) return false;
  try {
    if (c.isSynth) return listEquals(c.synthParams, normalisedSynthParams(x.params));
    final want = importInstrument(c.instrument!, x.data);
    return _holds(c, InstrumentPatch(params: want.params)) &&
        want.pads.entries.every((e) => _samePad(c.pads[e.key], e.value, sameSample));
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
