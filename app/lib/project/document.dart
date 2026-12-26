import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../state/instruments.dart';
import '../state/automation.dart';
import '../state/controller_links.dart';
import '../state/markers.dart';
import '../state/channel_misc.dart';
import '../state/channel_rack.dart';
import '../state/effects.dart' show FxSlot;
import '../state/mixer.dart';
import '../state/mixer_view.dart';
import '../state/patterns.dart';
import '../state/project_info.dart';
import '../state/project_state.dart';
import '../state/recording.dart';
import '../state/sampler_settings.dart';
import '../state/step_props.dart';
import '../state/notes.dart';
import '../state/tool_preview.dart';
import '../theme/settings.dart';

const kProjectFormat = 'musian';

/// 2: markers, time signatures, tempo automation, 16 effect slots.
/// 3: instrument channels, 64 inserts, track delay, pre-fader sends, effect
/// state B.
/// 4: controller links, project info, pan law (it changes the sound), effect 17.
/// A build that only knows an older one would open such a file without them, and
/// save it so.
const kProjectVersion = 4;

/// The file was written by a newer Musian.
class UnsupportedProjectVersion implements Exception {
  UnsupportedProjectVersion(this.version);
  final int version;
  @override
  String toString() => 'UnsupportedProjectVersion($version)';
}

// ---- strict JSON accessors: any wrong shape is a FormatException ----

T _get<T>(Map m, String k, [T? orElse]) {
  final v = m[k];
  if (v == null) {
    if (orElse != null) return orElse;
    throw FormatException('missing "$k"');
  }
  if (v is T) return v;
  if (T == double && v is int) return v.toDouble() as T;
  throw FormatException('"$k" has the wrong type');
}

/// For optional fields added later: a wrong type reads as missing.
T _opt<T>(Map m, String k, T orElse) {
  final v = m[k];
  if (v is T) return v;
  return T == double && v is int ? v.toDouble() as T : orElse;
}

List<Map> _list(Map m, String k) {
  final v = m[k];
  if (v == null) return const [];
  if (v is! List) throw FormatException('"$k" must be a list');
  return [
    for (final e in v)
      e is Map ? e : throw FormatException('"$k" holds a non-object'),
  ];
}

class ClipDoc {
  const ClipDoc({
    this.sample = '',
    this.pattern = 0,
    this.automation = 0,
    required this.start,
    this.offset = 0,
    required this.length,
    this.gain = 1,
    this.muted = false,
    this.originalBpm = 0,
    this.at,
  });

  /// Key into [ProjectDocument.samples] (audio clips).
  final String sample;

  /// [PatternDoc.id] of a pattern clip (`type: "pattern"`); 0 = audio clip.
  final int pattern;
  bool get isPattern => pattern > 0;

  /// [AutomationDoc.id] of an automation clip (`type: "automation"`), ticks.
  final int automation;
  bool get isAutomation => automation > 0;

  /// Frames at [ProjectDocument.sampleRate]; ticks (PPQ 96) for pattern clips.
  final int start, offset, length;
  final double gain;
  final bool muted;
  final double originalBpm;

  /// Exact start tick of an audio clip placed under a tempo map; null = [start].
  final double? at;

  Map<String, Object?> toJson() => isAutomation
      ? {
          'type': 'automation',
          'automation': automation,
          'startTicks': start,
          'lengthTicks': length,
          'offsetTicks': offset,
          'muted': muted,
        }
      : isPattern
      ? {
          'type': 'pattern',
          'pattern': pattern,
          'startTicks': start,
          'lengthTicks': length,
          'offsetTicks': offset,
          'muted': muted,
        }
      : {
          'sample': sample,
          'start': start,
          'offset': offset,
          'length': length,
          'gain': gain,
          'muted': muted,
          'originalBpm': originalBpm,
          'startTicks': ?at,
        };

  static ClipDoc fromJson(Map m) {
    final type = _get<String>(m, 'type', 'audio');
    if (type == 'pattern') {
      final id = _get<int>(m, 'pattern');
      if (id < 1) throw const FormatException('bad "pattern"');
      return ClipDoc(
        pattern: id,
        start: _get<int>(m, 'startTicks'),
        offset: _get<int>(m, 'offsetTicks', 0),
        length: _get<int>(m, 'lengthTicks'),
        muted: _get<bool>(m, 'muted', false),
      );
    }
    if (type == 'automation') {
      final id = _get<int>(m, 'automation');
      if (id < 1) throw const FormatException('bad "automation"');
      return ClipDoc(
        automation: id,
        start: _get<int>(m, 'startTicks'),
        offset: _get<int>(m, 'offsetTicks', 0),
        length: _get<int>(m, 'lengthTicks'),
        muted: _get<bool>(m, 'muted', false),
      );
    }
    if (type != 'audio') throw FormatException('unknown clip type "$type"');
    return ClipDoc(
      sample: _get<String>(m, 'sample'),
      start: _get<int>(m, 'start'),
      offset: _get<int>(m, 'offset', 0),
      length: _get<int>(m, 'length'),
      gain: _get<double>(m, 'gain', 1.0),
      muted: _get<bool>(m, 'muted', false),
      originalBpm: _get<double>(m, 'originalBpm', 0.0),
      at: m['startTicks'] == null ? null : _get<double>(m, 'startTicks'),
    );
  }
}

class AutoPointDoc {
  const AutoPointDoc({required this.t, required this.v, this.tension = 0, this.type = 0});
  final double t, v, tension;
  final int type;

  Map<String, Object?> toJson() => {'t': t, 'v': v, 'tension': tension, 'type': type};

  static AutoPointDoc fromJson(Map m) {
    final d = AutoPointDoc(
      t: _get<double>(m, 't'),
      v: _get<double>(m, 'v'),
      tension: _get<double>(m, 'tension', 0.0),
      type: _get<int>(m, 'type', 0),
    );
    if (!d.t.isFinite || d.t < 0 || !d.v.isFinite) throw const FormatException('bad point');
    return d;
  }
}

/// A controller link (plan 30); optional in files.
class ControllerLinkDoc {
  const ControllerLinkDoc(
      {required this.device, required this.channel, required this.cc, required this.kind, this.a = 0, this.b = 0, this.c = 0, this.name = ''});
  final String device, name;
  final int channel, cc, kind, a, b, c;

  Map<String, Object?> toJson() => {
        'device': device,
        'channel': channel,
        'cc': cc,
        'target': {'kind': kind, 'a': a, 'b': b, 'c': c},
        'name': name,
      };

  /// Null when damaged: a link is never a reason not to open a project.
  static ControllerLinkDoc? fromJson(Object? m) {
    if (m is! Map || m['target'] is! Map) return null;
    final t = m['target'] as Map;
    final n = [m['channel'], m['cc'], t['kind'], t['a'], t['b'], t['c']];
    final (device, name) = (m['device'], m['name']);
    if (n.any((x) => x is! int || x < 0) || device is! String) return null;
    final [channel, cc, kind, a, b, c] = n.cast<int>();
    if (channel > 15 || cc > 119) return null;
    return ControllerLinkDoc(
        device: device, channel: channel, cc: cc, kind: kind, a: a, b: b, c: c, name: name is String ? name : '');
  }
}

/// An automation: target {kind, a, b, c} (a = [ChannelDoc.id] for channel
/// kinds) and its points (clip-local ticks).
class AutomationDoc {
  const AutomationDoc({
    required this.id,
    required this.name,
    required this.kind,
    this.a = 0,
    this.b = 0,
    this.c = 0,
    this.length = kAutoDefaultTicks,
    this.points = const [],
  });
  final int id, kind, a, b, c, length;
  final String name;
  final List<AutoPointDoc> points;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'target': {'kind': kind, 'a': a, 'b': b, 'c': c},
        'lengthTicks': length,
        'points': [for (final p in points) p.toJson()],
      };

  static AutomationDoc fromJson(Map m) {
    final t = m['target'];
    if (t is! Map) throw const FormatException('missing "target"');
    final d = AutomationDoc(
      id: _get<int>(m, 'id'),
      name: _get<String>(m, 'name', ''),
      kind: _get<int>(t, 'kind'),
      a: _get<int>(t, 'a', 0),
      b: _get<int>(t, 'b', 0),
      c: _get<int>(t, 'c', 0),
      length: _get<int>(m, 'lengthTicks', kAutoDefaultTicks),
      points: [for (final p in _list(m, 'points')) AutoPointDoc.fromJson(p)],
    );
    if (d.id < 1 || d.length < 1) throw const FormatException('bad automation');
    return d;
  }
}

/// One channel's data inside a pattern ([ChannelDoc.id] = [channel]).
class PatternChannelDoc {
  const PatternChannelDoc(
      {required this.channel, this.steps = const [], this.notes = const [], this.props = const {}});
  final int channel;
  final List<bool> steps;
  final List<NoteDoc> notes;

  /// Step index -> non-default Graph Editor properties; saved as the
  /// optional `stepProps:{"i":{…}}` (only non-default fields).
  final Map<int, StepProps> props;

  Map<String, Object?> toJson() => {
        'channel': channel,
        'steps': steps,
        'notes': [for (final n in notes) n.toJson()],
        if (props.values.any((p) => !p.isDefault))
          'stepProps': {
            for (final e in props.entries)
              if (!e.value.isDefault) '${e.key}': e.value.toJson(),
          },
      };

  static PatternChannelDoc fromJson(Map m) {
    final steps = m['steps'];
    if (steps != null && (steps is! List || steps.any((e) => e is! bool))) {
      throw const FormatException('"steps" must be a list of booleans');
    }
    return PatternChannelDoc(
      channel: _get<int>(m, 'channel'),
      steps: steps == null ? const [] : List<bool>.from(steps as List),
      notes: [for (final n in _list(m, 'notes')) NoteDoc.fromJson(n)],
      props: _stepProps(m['stepProps']),
    );
  }
}

Map<int, StepProps> _stepProps(Object? raw) {
  if (raw == null) return const {};
  if (raw is! Map) throw const FormatException('"stepProps" must be an object');
  final out = <int, StepProps>{};
  for (final e in raw.entries) {
    final i = e.key is String ? int.tryParse(e.key as String) : null;
    if (i == null || i < 0 || i >= 512) continue;
    if (e.value is! Map) throw const FormatException('bad step props');
    out[i] = StepProps.fromJson(e.value as Map);
  }
  return out;
}

class PatternDoc {
  const PatternDoc({
    required this.id,
    required this.name,
    this.colorIndex = 0,
    this.length = kRackSteps,
    this.channels = const [],
  });
  final int id, colorIndex, length;
  final String name;
  final List<PatternChannelDoc> channels;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'colorIndex': colorIndex,
        'length': length,
        'channels': [for (final c in channels) c.toJson()],
      };

  static PatternDoc fromJson(Map m) {
    final d = PatternDoc(
      id: _get<int>(m, 'id'),
      name: _get<String>(m, 'name'),
      colorIndex: _get<int>(m, 'colorIndex', 0),
      length: _get<int>(m, 'length', kRackSteps),
      channels: [for (final c in _list(m, 'channels')) PatternChannelDoc.fromJson(c)],
    );
    if (d.id < 1 || d.length < 1 || d.length > 512) throw const FormatException('bad pattern');
    return d;
  }
}

class MarkerDoc {
  const MarkerDoc({
    required this.id,
    required this.tick,
    required this.name,
    this.type = 0,
    this.num = 4,
    this.den = 4,
  });

  /// [type]: 0 section, 1 time signature, 2 loop start, 3 loop end.
  final int id, tick, type, num, den;
  final String name;

  Map<String, Object?> toJson() =>
      {'id': id, 'tick': tick, 'name': name, 'type': type, 'num': num, 'den': den};

  static MarkerDoc fromJson(Map m) {
    final d = MarkerDoc(
      id: _get<int>(m, 'id'),
      tick: _get<int>(m, 'tick'),
      name: _get<String>(m, 'name', ''),
      type: _get<int>(m, 'type', 0),
      num: _get<int>(m, 'num', 4),
      den: _get<int>(m, 'den', 4),
    );
    if (d.id < 1 || d.tick < 0 || d.num < 1 || d.num > 32 || !const [1, 2, 4, 8, 16, 32].contains(d.den)) {
      throw const FormatException('bad marker');
    }
    return d;
  }
}

class TrackDoc {
  const TrackDoc({
    required this.id,
    required this.name,
    required this.colorIndex,
    this.volume = 0.8,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.insert = 0,
    this.clips = const [],
    this.locked = false,
    this.group = 0,
    this.collapsed = false,
  });

  /// [group]: document id of the group's parent track (0 = none).
  final int group;
  final bool locked, collapsed;
  final int id, colorIndex, insert;
  final String name;
  final double volume, pan;
  final bool mute, solo;
  final List<ClipDoc> clips;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'colorIndex': colorIndex,
        'volume': volume,
        'pan': pan,
        'mute': mute,
        'solo': solo,
        'insert': insert,
        'locked': locked,
        'group': group,
        'collapsed': collapsed,
        'clips': [for (final c in clips) c.toJson()],
      };

  static TrackDoc fromJson(Map m) => TrackDoc(
        id: _get<int>(m, 'id'),
        name: _get<String>(m, 'name'),
        colorIndex: _get<int>(m, 'colorIndex', 0),
        volume: _get<double>(m, 'volume', 0.8),
        pan: _get<double>(m, 'pan', 0.0),
        mute: _get<bool>(m, 'mute', false),
        solo: _get<bool>(m, 'solo', false),
        insert: _get<int>(m, 'insert', 0),
        locked: _get<bool>(m, 'locked', false),
        group: _get<int>(m, 'group', 0),
        collapsed: _get<bool>(m, 'collapsed', false),
        clips: [for (final c in _list(m, 'clips')) ClipDoc.fromJson(c)],
      );
}

class NoteDoc {
  const NoteDoc({
    required this.start,
    required this.length,
    required this.pitch,
    this.velocity = 0.78,
    this.muted = false,
    this.pan = 0,
    this.release = kDefaultRelease,
    this.modX = 0,
    this.modY = 0,
    this.fine = 0,
    this.slide = false,
    this.porta = false,
    this.color = 0,
  });

  NoteDoc.fromModel(NoteModel n)
      : this(
          start: n.start,
          length: n.length,
          pitch: n.pitch,
          velocity: n.velocity,
          muted: n.muted,
          pan: n.pan,
          release: n.release,
          modX: n.modX,
          modY: n.modY,
          fine: n.fine,
          slide: n.slide,
          porta: n.porta,
          color: n.color,
        );

  /// Ticks at PPQ 96.
  final int start, length, pitch;
  final double velocity;
  final bool muted;

  /// Plan 20 per-note properties (see [NoteModel]).
  final double pan, release, modX, modY, fine;
  final bool slide, porta;
  final int color;

  NoteModel toModel(int id) => NoteModel(
        id: id,
        start: start,
        length: length,
        pitch: pitch,
        velocity: velocity,
        muted: muted,
        pan: pan,
        release: release,
        modX: modX,
        modY: modY,
        fine: fine,
        slide: slide,
        porta: porta,
        color: color,
      );

  /// The plan-20 properties are written only when not default.
  Map<String, Object?> toJson() => {
        'start': start,
        'length': length,
        'pitch': pitch,
        'velocity': velocity,
        'muted': muted,
        if (pan != 0) 'pan': pan,
        if (release != kDefaultRelease) 'release': release,
        if (modX != 0) 'modX': modX,
        if (modY != 0) 'modY': modY,
        if (fine != 0) 'fine': fine,
        if (slide) 'slide': true,
        if (porta) 'porta': true,
        if (color != 0) 'color': color,
      };

  /// Missing properties (old files) take the defaults; out-of-range values are clamped.
  static NoteDoc fromJson(Map m) {
    double bi(String k, double d) => _get<double>(m, k, d).clamp(-1.0, 1.0);
    return NoteDoc(
      start: _get<int>(m, 'start'),
      length: _get<int>(m, 'length'),
      pitch: _get<int>(m, 'pitch'),
      velocity: _get<double>(m, 'velocity', 0.78),
      muted: _get<bool>(m, 'muted', false),
      pan: bi('pan', 0),
      release: _get<double>(m, 'release', kDefaultRelease).clamp(0.0, 1.0),
      modX: bi('modX', 0),
      modY: bi('modY', 0),
      fine: bi('fine', 0),
      slide: _get<bool>(m, 'slide', false),
      porta: _get<bool>(m, 'porta', false),
      color: _get<int>(m, 'color', 0).clamp(0, kNoteColors - 1),
    );
  }
}

/// Every text inside [json], map keys left out.
Iterable<String> stringsIn(Object? json) sync* {
  if (json is String) yield json;
  final inside = json is Map ? json.values : (json is List ? json : const <Object?>[]);
  for (final x in inside) {
    yield* stringsIn(x);
  }
}

class ChannelDoc {
  const ChannelDoc({
    required this.id,
    required this.name,
    this.sample = '',
    this.kind = kSampler,
    this.synthParams = const [],
    this.instrument = '',
    this.instrumentParams = const [],
    this.pads = const [],
    this.unknown = const {},
    this.samplerParams = kSamplerDefaults,
    this.misc = kMiscDefaults,
    this.volume = 0.78,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.insert = 0,
    this.steps = const [],
    this.notes = const [],
    this.originalBpm = 0,
    this.layerChildren = const [],
    this.colorIndex = 0,
    this.group = '',
    this.locked = false,
  });

  static const kSampler = 'sampler', kSynth = 'synth', kLayer = 'layer', kInstrument = 'instrument';
  bool get isSampler => kind == kSampler;
  bool get isInstrument => kind == kInstrument;

  /// Instrument channels: its stable name (one this version does not know is
  /// kept), normalised params and pads ([PadLayer.path] = sample key).
  final String instrument;
  final List<double> instrumentParams;
  final List<PadModel> pads;

  /// An instrument this version does not know: everything of its channel that
  /// is not common to all of them, as read and written again.
  final Map<String, Object?> unknown;
  static const _common = {
    'id', 'name', 'kind', 'colorIndex', 'group', 'locked', 'volume', 'pan', 'mute', 'solo', 'insert', 'steps', //
    'notes', 'originalBpm',
  };
  bool get isLayer => kind == kLayer;

  /// Layer channels: child [id]s (document ids).
  final List<int> layerChildren;
  final int colorIndex;
  final String group;
  final bool locked;

  final int id, insert;
  final String name;

  /// [kSampler], [kSynth], [kLayer] or [kInstrument]; files without it are
  /// samplers.
  final String kind;
  bool get isSynth => kind == kSynth;

  /// Normalised Musian Synth params (synth channels only).
  final List<double> synthParams;

  /// Sampler settings in engine units (samplers; some work on instruments); saved as the
  /// optional `sampler:{…}` block holding the non-default ones.
  final List<double> samplerParams;

  /// Channel Misc params (both kinds); saved as the optional `misc:{…}`
  /// block holding the non-default ones.
  final List<double> misc;

  /// Key into [ProjectDocument.samples] (samplers only; '' for synths).
  final String sample;
  final double volume, pan, originalBpm;
  final bool mute, solo;
  final List<bool> steps;
  final List<NoteDoc> notes;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind,
        if (isSampler) 'sample': sample,
        if (isLayer) 'layer': layerChildren,
        if (colorIndex != 0) 'colorIndex': colorIndex,
        if (group.isNotEmpty) 'group': group,
        if (locked) 'locked': true,
        if (isSynth) 'synth': {'params': synthParams},
        if (isInstrument && unknown.isEmpty) ...{
          'instrument': instrument,
          'params': instrumentParams,
          if (pads.any((p) => p != const PadModel())) 'pads': padsToJson(pads),
        },
        ...unknown,
        if (!isSynth && !isLayer && samplerParamsToJson(samplerParams).isNotEmpty)
          'sampler': samplerParamsToJson(samplerParams),
        if (miscParamsToJson(misc).isNotEmpty) 'misc': miscParamsToJson(misc),
        'volume': volume,
        'pan': pan,
        'mute': mute,
        'solo': solo,
        'insert': insert,
        'steps': steps,
        'notes': [for (final n in notes) n.toJson()],
        'originalBpm': originalBpm,
      };

  static ChannelDoc fromJson(Map m) {
    final steps = m['steps'];
    if (steps != null && (steps is! List || steps.any((e) => e is! bool))) {
      throw const FormatException('"steps" must be a list of booleans');
    }
    final kind = _get<String>(m, 'kind', kSampler);
    var unknown = const <String, Object?>{};
    if (kind == kInstrument) {
      final type = m['instrument'];
      if (type is! String || instrumentOfType(type) == null) {
        unknown = {
          for (final e in m.entries)
            if (e.key is String && !_common.contains(e.key)) e.key as String: e.value,
        };
        if (unknown.isEmpty) unknown = const {'instrument': ''};
        m = {for (final e in m.entries) if (_common.contains(e.key)) e.key: e.value};
        m['instrument'] = type is String ? type : '';
      }
    }
    if (kind != kSampler && kind != kSynth && kind != kLayer && kind != kInstrument) {
      throw FormatException('unknown channel kind "$kind"');
    }
    final synth = kind == kSynth, layer = kind == kLayer;
    final kids = m['layer'];
    if (kids != null && (kids is! List || kids.any((e) => e is! int))) {
      throw const FormatException('"layer" must be a list of channel ids');
    }
    var params = const <double>[];
    if (synth) {
      final sm = m['synth'];
      if (sm != null && sm is! Map) throw const FormatException('"synth" must be an object');
      final raw = (sm as Map?)?['params'];
      if (raw != null && raw is! List) throw const FormatException('"params" must be a list');
      params = [
        for (final v in (raw as List?) ?? const [])
          v is num ? v.toDouble() : throw const FormatException('"params" holds a non-number'),
      ];
    }
    final inst = kind == kInstrument, type = inst ? _get<String>(m, 'instrument') : '';
    final hasPads = inst && (m['pads'] != null || (instrumentOfType(type)?.hasPads ?? false));
    var sampler = kSamplerDefaults;
    if (!synth && !layer && m['sampler'] != null) {
      final sm = m['sampler'];
      if (sm is! Map) throw const FormatException('"sampler" must be an object');
      Map<String, Object?> numbers(Map src, String what) => {
            for (final e in src.entries)
              if (e.key is String)
                e.key as String:
                    e.value is num ? e.value as num : throw FormatException('"$what" holds a non-number'),
          };
      final ins = sm['ins'];
      if (ins != null && ins is! Map) throw const FormatException('"ins" must be an object');
      sampler = normalisedSamplerParams({
        ...numbers({...sm}..remove('ins'), 'sampler'),
        if (ins is Map)
          'ins': {
            for (final t in ins.entries)
              if (t.key is String)
                t.key as String: t.value is Map
                    ? numbers(t.value as Map, 'ins')
                    : throw const FormatException('"ins" targets must be objects'),
          },
      });
    }
    var misc = kMiscDefaults;
    if (m['misc'] case final mm?) {
      if (mm is! Map) throw const FormatException('"misc" must be an object');
      misc = normalisedMiscParams({
        for (final e in mm.entries)
          if (e.key is String)
            e.key as String: e.value is num ? e.value as num : throw const FormatException('"misc" holds a non-number'),
      });
    }
    return ChannelDoc(
      id: _get<int>(m, 'id'),
      samplerParams: sampler,
      misc: misc,
      name: _get<String>(m, 'name'),
      kind: kind,
      synthParams: params,
      instrument: type,
      unknown: unknown,
      instrumentParams: inst ? instrumentParamsFromJson(m['params']) : const [],
      pads: hasPads ? padsFromJson(m['pads']) : const [],
      sample: kind == kSampler ? _get<String>(m, 'sample') : '',
      layerChildren: layer && kids != null ? List<int>.from(kids as List) : const [],
      colorIndex: _get<int>(m, 'colorIndex', 0),
      group: _get<String>(m, 'group', ''),
      locked: _get<bool>(m, 'locked', false),
      volume: _get<double>(m, 'volume', 0.78),
      pan: _get<double>(m, 'pan', 0.0),
      mute: _get<bool>(m, 'mute', false),
      solo: _get<bool>(m, 'solo', false),
      insert: _get<int>(m, 'insert', 0),
      steps: steps == null ? const [] : List<bool>.from(steps as List),
      notes: [for (final n in _list(m, 'notes')) NoteDoc.fromJson(n)],
      originalBpm: _get<double>(m, 'originalBpm', 0.0),
    );
  }
}

/// One loaded effect slot. [type] is kept as read: the loader skips
/// unknown types (newer file) with a hint.
/// One mixer send (to insert 1..64). [sidechain]: silent sidechain-only link.
class SendDoc {
  const SendDoc({required this.to, this.level = 1, this.sidechain = false, this.pre = false});
  final int to;
  final double level;
  final bool sidechain, pre;

  Map<String, Object?> toJson() => {'to': to, 'level': level, 'sidechain': sidechain, if (pre) 'pre': true};

  static SendDoc fromJson(Map m) => SendDoc(
        to: _get<int>(m, 'to'),
        level: _get<double>(m, 'level', 1.0),
        sidechain: _get<bool>(m, 'sidechain', false),
        pre: _opt(m, 'pre', false),
      );
}

class FxDoc {
  const FxDoc({
    required this.slot,
    required this.type,
    this.name,
    this.enabled = true,
    this.mix = 1,
    this.params = const [],
    this.colorIndex,
    this.other,
    this.onB = false,
  });

  final int? colorIndex;

  /// (params, mix) of the state not in use, or null (A/B comparison).
  final (List<double>, double)? other;
  final bool onB;

  final int slot, type;
  final String? name;
  final bool enabled;
  final double mix;

  /// Normalised 0..1, engine parameter order.
  final List<double> params;

  Map<String, Object?> toJson() => {
        'slot': slot,
        'type': type,
        'name': name,
        'enabled': enabled,
        'mix': mix,
        'params': params,
        'color': ?colorIndex,
        if (other case (final ps, final mix)?) 'other': {'params': ps, 'mix': mix},
        if (onB) 'onB': true,
      };

  static FxDoc fromJson(Map m) {
    final other = m['other'];
    final name = m['name'];
    if (name != null && name is! String) throw const FormatException('"name" has the wrong type');
    return FxDoc(
      slot: _get<int>(m, 'slot'),
      type: _get<int>(m, 'type'),
      name: name as String?,
      enabled: _get<bool>(m, 'enabled', true),
      mix: _get<double>(m, 'mix', 1.0),
      params: _params(m),
      colorIndex: _optInt(m, 'color'),
      other: other is Map && (other['params'] is List) && (other['params'] as List).every((v) => v is num)
          ? (_params(other), _opt<double>(other, 'mix', 1))
          : null,
      onB: _opt(m, 'onB', false),
    );
  }

  static List<double> _params(Map m) {
    final raw = m['params'];
    if (raw != null && raw is! List) throw const FormatException('"params" must be a list');
    return [
      for (final v in (raw as List?) ?? const [])
        v is num ? v.toDouble() : throw const FormatException('"params" holds a non-number'),
    ];
  }
}

class InsertDoc {
  const InsertDoc({
    required this.index,
    required this.name,
    this.volume = kInsertDefaultVolume,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.stereoSep = 0,
    this.phase = false,
    this.swap = false,
    this.eq = const [(100, 0), (1000, 0), (8000, 0)],
    this.eqQ = const [],
    this.delayMs = 0,
    this.locked = false,
    this.colorIndex,
    this.icon,
    this.dock = 1,
    this.fx = const [],
    this.slotsOn = true,
    this.sends = const [],
    this.toMaster = true,
    this.inputDevice = '',
    this.inputMode = 0,
    this.inputName = '',
  });

  /// Audio input by device id ('' = none), channel mode (0 canal 1, 1 canal 2,
  /// 2 estéreo) and the device name when saved (shown if it is missing).
  final String inputDevice, inputName;
  final int inputMode;

  final List<SendDoc> sends;
  final bool toMaster;

  /// Loaded slots only (missing = all empty).
  final List<FxDoc> fx;
  final bool slotsOn;

  final int index;
  final String name;
  final double volume, pan, stereoSep;
  final bool mute, solo, phase, swap;

  /// (freq, gain) per band.
  final List<(double, double)> eq;

  /// Q per band; null (or missing) = the band's default.
  final List<double?> eqQ;

  /// Track delay, ms.
  final double delayMs;

  /// Mute lock.
  final bool locked;
  final int? colorIndex;

  /// Icon id, or null.
  final String? icon;

  /// 0 left, 1 centre, 2 right.
  final int dock;

  Map<String, Object?> toJson() => {
        'index': index,
        'name': name,
        'volume': volume,
        'pan': pan,
        'mute': mute,
        'solo': solo,
        'stereoSep': stereoSep,
        'phase': phase,
        'swap': swap,
        'eq': [
          for (final (k, b) in eq.indexed)
            {'freq': b.$1, 'gain': b.$2, if (k < eqQ.length) 'q': ?eqQ[k]}
        ],
        if (delayMs != 0) 'delayMs': delayMs,
        if (locked) 'locked': true,
        'color': ?colorIndex,
        'icon': ?icon,
        if (dock != 1) 'dock': dock,
        if (fx.isNotEmpty) 'fx': [for (final f in fx) f.toJson()],
        if (!slotsOn) 'slotsOn': false,
        if (sends.isNotEmpty) 'sends': [for (final s in sends) s.toJson()],
        if (!toMaster) 'toMaster': false,
        if (inputDevice.isNotEmpty)
          'input': {'device': inputDevice, 'mode': inputMode, 'name': inputName},
      };

  static InsertDoc fromJson(Map m) => InsertDoc(
        index: _get<int>(m, 'index'),
        name: _get<String>(m, 'name'),
        volume: _get<double>(m, 'volume', kInsertDefaultVolume),
        pan: _get<double>(m, 'pan', 0.0),
        mute: _get<bool>(m, 'mute', false),
        solo: _get<bool>(m, 'solo', false),
        stereoSep: _get<double>(m, 'stereoSep', 0.0),
        phase: _get<bool>(m, 'phase', false),
        swap: _get<bool>(m, 'swap', false),
        eq: [
          for (final b in _list(m, 'eq'))
            (_get<double>(b, 'freq'), _get<double>(b, 'gain')),
        ],
        eqQ: [for (final b in _list(m, 'eq')) b['q'] is num ? _opt<double>(b, 'q', 0) : null],
        delayMs: _opt<double>(m, 'delayMs', 0),
        locked: _opt(m, 'locked', false),
        colorIndex: _optInt(m, 'color'),
        icon: m['icon'] is String ? m['icon'] as String : null,
        dock: _opt(m, 'dock', 1),
        fx: [for (final f in _list(m, 'fx')) FxDoc.fromJson(f)],
        slotsOn: _get<bool>(m, 'slotsOn', true),
        sends: [for (final s in _list(m, 'sends')) SendDoc.fromJson(s)],
        toMaster: _get<bool>(m, 'toMaster', true),
        inputDevice: m['input'] is Map ? _get<String>(m['input'] as Map, 'device', '') : '',
        inputMode: m['input'] is Map ? _get<int>(m['input'] as Map, 'mode', 0) : 0,
        inputName: m['input'] is Map ? _get<String>(m['input'] as Map, 'name', '') : '',
      );
}

/// Pure-data snapshot of a project. Clip positions are
/// frames at [sampleRate]; a loader on a device with another rate rescales.
class ProjectDocument {
  const ProjectDocument({
    this.bpm = 120,
    this.swing = 0,
    this.patternLength = kRackSteps,
    this.songMode = false,
    this.metronome = false,
    this.masterVolume = 0.8,
    this.stretch = true,
    this.sampleRate = 48000,
    this.tracks = const [],
    this.channels = const [],
    this.mixer = const [],
    this.samples = const {},
    this.missing = const {},
    this.patterns = const [],
    this.currentPattern = 1,
    this.automations = const [],
    this.controllerLinks = const [],
    this.markers = const [],
    this.view = const {},
    this.info = const {},
    this.panLaw = 0,
  });

  /// Title, author, genre and comments; absent when not filled in.
  final Map<String, String> info;

  /// 0 circular (all files written before it), 1 triangular.
  final int panLaw;

  /// How the windows show the project (`{'mixer': {...}}`): never sound, so
  /// anything unknown in it is ignored.
  final Map<String, Object?> view;

  /// Empty in files written before markers (plan 22).
  final List<MarkerDoc> markers;

  /// Empty in files written before automation clips.
  final List<AutomationDoc> automations;
  final List<ControllerLinkDoc> controllerLinks;

  /// Empty in files written before patterns: the channels' steps/notes are
  /// then Pattern 1 (length [patternLength]).
  final List<PatternDoc> patterns;
  final int currentPattern;

  final double bpm, swing, masterVolume;
  final int patternLength, sampleRate;
  final bool songMode, metronome, stretch;
  final List<TrackDoc> tracks;
  final List<ChannelDoc> channels;
  final List<InsertDoc> mixer;

  /// Sample key -> location. In memory (from [captureDocument]) this is the
  /// source file path; in a written/read document it is `samples/<file>`
  /// inside the zip.
  final Map<String, String> samples;

  /// Sample key -> original source path, for samples whose audio could not be
  /// found when saving (written documents only; their keys are not in [samples]).
  final Map<String, String> missing;

  ProjectDocument copyWith({
    List<TrackDoc>? tracks,
    List<ChannelDoc>? channels,
    Map<String, String>? samples,
    Map<String, String>? missing,
  }) =>
      ProjectDocument(
        missing: missing ?? this.missing,
        bpm: bpm,
        swing: swing,
        patternLength: patternLength,
        songMode: songMode,
        metronome: metronome,
        masterVolume: masterVolume,
        stretch: stretch,
        sampleRate: sampleRate,
        tracks: tracks ?? this.tracks,
        channels: channels ?? this.channels,
        mixer: mixer,
        samples: samples ?? this.samples,
        patterns: patterns,
        currentPattern: currentPattern,
        automations: automations,
        controllerLinks: controllerLinks,
        markers: markers,
        view: view,
        info: info,
        panLaw: panLaw,
      );

  Map<String, Object?> toJson() => {
        'format': kProjectFormat,
        'version': kProjectVersion,
        'bpm': bpm,
        'swing': swing,
        'patternLength': patternLength,
        'songMode': songMode,
        'metronome': metronome,
        'masterVolume': masterVolume,
        'stretch': stretch,
        'sampleRate': sampleRate,
        'tracks': [for (final t in tracks) t.toJson()],
        'channels': [for (final c in channels) c.toJson()],
        'mixer': [for (final i in mixer) i.toJson()],
        'patterns': [for (final p in patterns) p.toJson()],
        'currentPattern': currentPattern,
        'automation': [for (final a in automations) a.toJson()],
        if (controllerLinks.isNotEmpty) 'controllerLinks': [for (final l in controllerLinks) l.toJson()],
        'markers': [for (final m in markers) m.toJson()],
        if (view.isNotEmpty) 'view': view,
        if (info.isNotEmpty) 'info': info,
        if (panLaw != 0) 'panLaw': panLaw,
        'samples': samples,
        if (missing.isNotEmpty) 'missing': missing,
      };

  static ProjectDocument fromJson(Map m) {
    if (m['format'] != kProjectFormat) {
      throw const FormatException('not a Musian project');
    }
    final v = m['version'];
    if (v is! int) throw const FormatException('bad version');
    if (v > kProjectVersion) throw UnsupportedProjectVersion(v);
    if (v < 1) throw const FormatException('bad version');
    final samples = m['samples'];
    if (samples != null &&
        (samples is! Map || samples.values.any((e) => e is! String))) {
      throw const FormatException('"samples" must map names to paths');
    }
    final missing = m['missing'];
    if (missing != null && (missing is! Map || missing.values.any((e) => e is! String))) {
      throw const FormatException('"missing" must map names to paths');
    }
    final doc = ProjectDocument(
      bpm: _get<double>(m, 'bpm', 120.0),
      swing: _get<double>(m, 'swing', 0.0),
      patternLength: _get<int>(m, 'patternLength', kRackSteps),
      songMode: _get<bool>(m, 'songMode', false),
      metronome: _get<bool>(m, 'metronome', false),
      masterVolume: _get<double>(m, 'masterVolume', 0.8),
      stretch: _get<bool>(m, 'stretch', true),
      sampleRate: _get<int>(m, 'sampleRate', 48000),
      tracks: [for (final t in _list(m, 'tracks')) TrackDoc.fromJson(t)],
      channels: [for (final c in _list(m, 'channels')) ChannelDoc.fromJson(c)],
      mixer: [for (final i in _list(m, 'mixer')) InsertDoc.fromJson(i)],
      samples: samples == null ? const {} : Map<String, String>.from(samples as Map),
      missing: missing == null ? const {} : Map<String, String>.from(missing as Map),
      patterns: [for (final p in _list(m, 'patterns')) PatternDoc.fromJson(p)],
      currentPattern: _get<int>(m, 'currentPattern', 1),
      automations: [for (final a in _list(m, 'automation')) AutomationDoc.fromJson(a)],
      controllerLinks: [
        if (m['controllerLinks'] case final List<Object?> l)
          for (final x in l) ?ControllerLinkDoc.fromJson(x),
      ],
      markers: [for (final x in _list(m, 'markers')) MarkerDoc.fromJson(x)],
      view: m['view'] is Map ? Map<String, Object?>.from(m['view'] as Map) : const {},
      info: {
        if (m['info'] case final Map i)
          for (final e in i.entries)
            if (e.key is String && e.value is String) e.key as String: e.value as String,
      },
      panLaw: _optInt(m, 'panLaw') ?? 0,
    );
    for (final k in [
      for (final t in doc.tracks)
        for (final c in t.clips)
          if (!c.isPattern && !c.isAutomation) c.sample,
      for (final c in doc.channels)
        if (c.isSampler) c.sample,
      for (final c in doc.channels)
        for (final p in c.pads)
          for (final l in p.layers.nonNulls) l.path,
    ]) {
      if (!doc.samples.containsKey(k) && !doc.missing.containsKey(k)) throw FormatException('unknown sample "$k"');
    }
    return doc;
  }
}

/// An optional whole number; anything else reads as none.
int? _optInt(Map m, String key) => m[key] is int ? m[key] as int : null;

T _read<T>(Object ref, ProviderListenable<T> p) => switch (ref) {
      WidgetRef r => r.read(p),
      Ref r => r.read(p),
      ProviderContainer c => c.read(p),
      _ => throw ArgumentError('expected Ref, WidgetRef or ProviderContainer'),
    };

/// Slot [k] as saved.
FxDoc slotDoc(int k, FxSlot s) => FxDoc(
      slot: k,
      type: s.type,
      name: s.name,
      enabled: s.enabled,
      mix: s.mix,
      params: s.params,
      colorIndex: s.colorIndex,
      other: s.other == null ? null : (s.other!.params, s.other!.mix),
      onB: s.onB,
    );

/// Snapshots the live project. [ref] is a `Ref`, `WidgetRef` or `ProviderContainer`.
ProjectDocument captureDocument(Object ref) {
  final p = _read(ref, projectProvider);
  final ps = _read(ref, projectProvider.notifier);
  final rack = _read(ref, channelRackProvider);
  final pats = _read(ref, patternsProvider);
  final mixer = _read(ref, mixerProvider);
  final autos = _read(ref, automationsProvider);
  final settings = _read(ref, settingsProvider);
  final rec = _read(ref, recordingProvider);
  final preview = _read(ref, toolPreviewProvider);
  // An open tool dialog's preview is not saved: write the notes it replaced.
  List<NoteModel> notesOf(int channel, int pattern, List<NoteModel> live) =>
      preview != null && preview.channel == channel && preview.pattern == pattern
          ? preview.before
          : live;

  // An unknown instrument's samples keep the keys its data names them by.
  final kept = <String, String>{for (final c in rack) ...c.unknownSamples};
  final keys = <String, String>{}; // source path -> key
  var next = 0;
  String keyFor(String path) => keys.putIfAbsent(path, () {
        do {
          next++;
        } while (kept.containsKey('s$next'));
        return 's$next';
      });

  final tracks = [
    for (final t in p.tracks)
      TrackDoc(
        id: t.id,
        name: t.name,
        colorIndex: t.colorIndex,
        volume: t.volume,
        mute: t.mute,
        solo: t.solo,
        insert: t.insert,
        locked: t.locked,
        group: t.group,
        collapsed: t.collapsed,
        clips: [
          for (final c in t.clips)
            if (c.isAutomation)
              ClipDoc(
                automation: c.automation,
                start: c.ticks!.start,
                offset: c.ticks!.offset,
                length: c.ticks!.length,
                muted: c.muted,
              )
            else if (c.isPattern)
              ClipDoc(
                pattern: c.pattern,
                start: c.ticks!.start,
                offset: c.ticks!.offset,
                length: c.ticks!.length,
                muted: c.muted,
              )
            else
              ClipDoc(
              sample: keyFor(c.path),
              start: c.info.startFrame,
              offset: (c.offsetFrames * ps.projectBpmScale(c)).round(),
              length: (c.info.lengthFrames * ps.projectBpmScale(c)).round(),
              gain: c.gain,
              muted: c.muted,
              originalBpm: c.originalBpm,
              at: ps.tempoMapped ? c.at : null,
            ),
        ],
      ),
  ];
  final channels = [
    for (final c in rack)
      ChannelDoc(
        id: c.id,
        name: c.name,
        kind: switch (c.kind) {
          ChannelKind.synth => ChannelDoc.kSynth,
          ChannelKind.layer => ChannelDoc.kLayer,
          ChannelKind.sampler => ChannelDoc.kSampler,
          ChannelKind.instrument => ChannelDoc.kInstrument,
        },
        synthParams: c.isSynth ? List.of(c.synthParams) : const [],
        instrument: c.instrumentType,
        instrumentParams: c.instrumentParams,
        unknown: c.unknown,
        pads: [
          for (final p in c.pads)
            PadModel(insert: p.insert, layers: [for (final l in p.layers) l?.withPath(keyFor(l.path))]),
        ],
        samplerParams: c.isSampler || c.isInstrument ? c.samplerParams : kSamplerDefaults,
        misc: c.misc,
        sample: c.isSampler ? keyFor(c.path) : '',
        layerChildren: c.layerChildren,
        colorIndex: c.colorIndex,
        group: c.group,
        locked: c.locked,
        volume: c.volume,
        pan: c.pan,
        mute: c.mute,
        solo: c.solo,
        insert: c.insert,
        steps: List.of(c.steps),
        originalBpm: c.isSampler ? bpmFromFileName(c.path) ?? 0 : 0,
        notes: [
          for (final n in notesOf(c.id, pats.current, c.notes))
            NoteDoc.fromModel(n),
        ],
      ),
  ];
  return ProjectDocument(
    bpm: p.bpm,
    swing: p.swing,
    patternLength: pats.currentPattern.length,
    patterns: [
      for (final pt in pats.patterns)
        PatternDoc(
          id: pt.id,
          name: pt.name,
          colorIndex: pt.colorIndex,
          length: pt.length,
          channels: [
            for (final c in rack)
              if (pt.channels[c.id] case final d? when !d.isEmpty)
                PatternChannelDoc(
                  channel: c.id,
                  steps: List.of(d.steps),
                  props: d.props,
                  notes: [
                    for (final n in notesOf(c.id, pt.id, d.notes))
                      NoteDoc.fromModel(n),
                  ],
                ),
          ],
        ),
    ],
    currentPattern: pats.current,
    controllerLinks: [
      for (final l in _read(ref, controllerLinksProvider).links)
        ControllerLinkDoc(
          device: l.device,
          channel: l.channel,
          cc: l.cc,
          kind: l.target.kind,
          a: l.target.a,
          b: l.target.b,
          c: l.target.c,
          name: l.name,
        ),
    ],
    automations: [
      for (final a in autos)
        AutomationDoc(
          id: a.id,
          name: a.name,
          kind: a.target.kind,
          a: a.target.a,
          b: a.target.b,
          c: a.target.c,
          length: a.length,
          points: [
            for (final p in a.points)
              AutoPointDoc(t: p.t, v: p.v, tension: p.tension, type: p.type.index),
          ],
        ),
    ],
    songMode: p.songMode,
    metronome: p.metronome,
    masterVolume: p.masterVolume,
    stretch: settings.stretchSamplesToBpm,
    sampleRate: p.sampleRate,
    tracks: tracks,
    channels: channels,
    mixer: [
      for (final i in mixer)
        InsertDoc(
          index: i.index,
          name: i.name,
          volume: i.volume,
          pan: i.pan,
          mute: i.mute,
          solo: i.solo,
          stereoSep: i.stereoSep,
          phase: i.phase,
          swap: i.swap,
          eq: [for (final b in i.eq) (b.freq, b.gain)],
          eqQ: i.eq.any((b) => b.q != null) ? [for (final b in i.eq) b.q] : const [],
          delayMs: i.delayMs,
          locked: i.locked,
          colorIndex: i.colorIndex,
          icon: i.icon,
          dock: i.dock.index,
          slotsOn: i.slotsOn,
          toMaster: i.toMaster,
          inputDevice: rec.inputs[i.index]?.deviceId ?? '',
          inputMode: rec.inputs[i.index]?.mode ?? 0,
          inputName: rec.inputs[i.index]?.name ?? '',
          sends: [
            for (final e in i.sends.entries)
              SendDoc(to: e.key, level: e.value.level, sidechain: e.value.sidechain, pre: e.value.pre),
          ],
          fx: [
            for (var k = 0; k < i.slots.length; k++)
              if (!i.slots[k].isEmpty)
                slotDoc(k, i.slots[k]),
          ],
        ),
    ],
    markers: [
      for (final m in _read(ref, markersProvider))
        MarkerDoc(id: m.id, tick: m.tick, name: m.name, type: m.type.index, num: m.num, den: m.den),
    ],
    view: {'mixer': ?_read(ref, mixerViewProvider).toJson()},
    info: _read(ref, projectInfoProvider).texts,
    panLaw: _read(ref, projectInfoProvider).panLaw.index,
    samples: {for (final e in keys.entries) e.value: e.key, ...kept},
  );
}
