import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../state/channel_rack.dart';
import '../state/mixer.dart';
import '../state/patterns.dart';
import '../state/project_state.dart';
import '../theme/settings.dart';

const kProjectFormat = 'musian';
const kProjectVersion = 1;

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
    required this.start,
    this.offset = 0,
    required this.length,
    this.gain = 1,
    this.muted = false,
    this.originalBpm = 0,
  });

  /// Key into [ProjectDocument.samples] (audio clips).
  final String sample;

  /// [PatternDoc.id] of a pattern clip (`type: "pattern"`); 0 = audio clip.
  final int pattern;
  bool get isPattern => pattern > 0;

  /// Frames at [ProjectDocument.sampleRate]; ticks (PPQ 96) for pattern clips.
  final int start, offset, length;
  final double gain;
  final bool muted;
  final double originalBpm;

  Map<String, Object?> toJson() => isPattern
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
    if (type != 'audio') throw FormatException('unknown clip type "$type"');
    return ClipDoc(
      sample: _get<String>(m, 'sample'),
      start: _get<int>(m, 'start'),
      offset: _get<int>(m, 'offset', 0),
      length: _get<int>(m, 'length'),
      gain: _get<double>(m, 'gain', 1.0),
      muted: _get<bool>(m, 'muted', false),
      originalBpm: _get<double>(m, 'originalBpm', 0.0),
    );
  }
}

/// One channel's data inside a pattern ([ChannelDoc.id] = [channel]).
class PatternChannelDoc {
  const PatternChannelDoc({required this.channel, this.steps = const [], this.notes = const []});
  final int channel;
  final List<bool> steps;
  final List<NoteDoc> notes;

  Map<String, Object?> toJson() => {
        'channel': channel,
        'steps': steps,
        'notes': [for (final n in notes) n.toJson()],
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
    );
  }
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
  });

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
  });

  /// Ticks at PPQ 96.
  final int start, length, pitch;
  final double velocity;
  final bool muted;

  Map<String, Object?> toJson() => {
        'start': start,
        'length': length,
        'pitch': pitch,
        'velocity': velocity,
        'muted': muted,
      };

  static NoteDoc fromJson(Map m) => NoteDoc(
        start: _get<int>(m, 'start'),
        length: _get<int>(m, 'length'),
        pitch: _get<int>(m, 'pitch'),
        velocity: _get<double>(m, 'velocity', 0.78),
        muted: _get<bool>(m, 'muted', false),
      );
}

class ChannelDoc {
  const ChannelDoc({
    required this.id,
    required this.name,
    this.sample = '',
    this.kind = kSampler,
    this.synthParams = const [],
    this.volume = 0.78,
    this.pan = 0,
    this.mute = false,
    this.solo = false,
    this.insert = 0,
    this.steps = const [],
    this.notes = const [],
    this.originalBpm = 0,
  });

  static const kSampler = 'sampler', kSynth = 'synth';

  final int id, insert;
  final String name;

  /// [kSampler] or [kSynth]; files without it are samplers.
  final String kind;
  bool get isSynth => kind == kSynth;

  /// Normalised Musian Synth params (synth channels only).
  final List<double> synthParams;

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
        if (!isSynth) 'sample': sample,
        if (isSynth) 'synth': {'params': synthParams},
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
    if (kind != kSampler && kind != kSynth) throw FormatException('unknown channel kind "$kind"');
    final synth = kind == kSynth;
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
    return ChannelDoc(
      id: _get<int>(m, 'id'),
      name: _get<String>(m, 'name'),
      kind: kind,
      synthParams: params,
      sample: synth ? '' : _get<String>(m, 'sample'),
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
/// One mixer send (to insert 1..32). [sidechain]: silent sidechain-only link.
class SendDoc {
  const SendDoc({required this.to, this.level = 1, this.sidechain = false});
  final int to;
  final double level;
  final bool sidechain;

  Map<String, Object?> toJson() => {'to': to, 'level': level, 'sidechain': sidechain};

  static SendDoc fromJson(Map m) => SendDoc(
        to: _get<int>(m, 'to'),
        level: _get<double>(m, 'level', 1.0),
        sidechain: _get<bool>(m, 'sidechain', false),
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
  });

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
      };

  static FxDoc fromJson(Map m) {
    final raw = m['params'];
    if (raw != null && raw is! List) throw const FormatException('"params" must be a list');
    final name = m['name'];
    if (name != null && name is! String) throw const FormatException('"name" has the wrong type');
    return FxDoc(
      slot: _get<int>(m, 'slot'),
      type: _get<int>(m, 'type'),
      name: name as String?,
      enabled: _get<bool>(m, 'enabled', true),
      mix: _get<double>(m, 'mix', 1.0),
      params: [
        for (final v in (raw as List?) ?? const [])
          v is num ? v.toDouble() : throw const FormatException('"params" holds a non-number'),
      ],
    );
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
    this.fx = const [],
    this.slotsOn = true,
    this.sends = const [],
    this.toMaster = true,
  });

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
          for (final b in eq) {'freq': b.$1, 'gain': b.$2}
        ],
        if (fx.isNotEmpty) 'fx': [for (final f in fx) f.toJson()],
        if (!slotsOn) 'slotsOn': false,
        if (sends.isNotEmpty) 'sends': [for (final s in sends) s.toJson()],
        if (!toMaster) 'toMaster': false,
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
        fx: [for (final f in _list(m, 'fx')) FxDoc.fromJson(f)],
        slotsOn: _get<bool>(m, 'slotsOn', true),
        sends: [for (final s in _list(m, 'sends')) SendDoc.fromJson(s)],
        toMaster: _get<bool>(m, 'toMaster', true),
      );
}

/// Pure-data snapshot of a project (schema version 1). Clip positions are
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
    this.patterns = const [],
    this.currentPattern = 1,
  });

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

  ProjectDocument copyWith({
    List<TrackDoc>? tracks,
    List<ChannelDoc>? channels,
    Map<String, String>? samples,
  }) =>
      ProjectDocument(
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
        'samples': samples,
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
      patterns: [for (final p in _list(m, 'patterns')) PatternDoc.fromJson(p)],
      currentPattern: _get<int>(m, 'currentPattern', 1),
    );
    for (final k in [
      for (final t in doc.tracks)
        for (final c in t.clips)
          if (!c.isPattern) c.sample,
      for (final c in doc.channels)
        if (!c.isSynth) c.sample,
    ]) {
      if (!doc.samples.containsKey(k)) throw FormatException('unknown sample "$k"');
    }
    return doc;
  }
}

T _read<T>(Object ref, ProviderListenable<T> p) => switch (ref) {
      WidgetRef r => r.read(p),
      Ref r => r.read(p),
      ProviderContainer c => c.read(p),
      _ => throw ArgumentError('expected Ref, WidgetRef or ProviderContainer'),
    };

/// Snapshots the live project. [ref] is a `Ref`, `WidgetRef` or `ProviderContainer`.
ProjectDocument captureDocument(Object ref) {
  final p = _read(ref, projectProvider);
  final rack = _read(ref, channelRackProvider);
  final pats = _read(ref, patternsProvider);
  final mixer = _read(ref, mixerProvider);
  final settings = _read(ref, settingsProvider);

  final keys = <String, String>{}; // source path -> key
  String keyFor(String path) => keys.putIfAbsent(path, () => 's${keys.length + 1}');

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
        clips: [
          for (final c in t.clips)
            if (c.isPattern)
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
              offset: c.offsetFrames,
              length: c.info.lengthFrames,
              gain: c.gain,
              muted: c.muted,
              originalBpm: c.originalBpm,
            ),
        ],
      ),
  ];
  final channels = [
    for (final c in rack)
      ChannelDoc(
        id: c.id,
        name: c.name,
        kind: c.isSynth ? ChannelDoc.kSynth : ChannelDoc.kSampler,
        synthParams: c.isSynth ? List.of(c.synthParams) : const [],
        sample: c.isSynth ? '' : keyFor(c.path),
        volume: c.volume,
        pan: c.pan,
        mute: c.mute,
        solo: c.solo,
        insert: c.insert,
        steps: List.of(c.steps),
        originalBpm: c.isSynth ? 0 : bpmFromFileName(c.path) ?? 0,
        notes: [
          for (final n in c.notes)
            NoteDoc(
                start: n.start,
                length: n.length,
                pitch: n.pitch,
                velocity: n.velocity,
                muted: n.muted),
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
                  notes: [
                    for (final n in d.notes)
                      NoteDoc(
                          start: n.start,
                          length: n.length,
                          pitch: n.pitch,
                          velocity: n.velocity,
                          muted: n.muted),
                  ],
                ),
          ],
        ),
    ],
    currentPattern: pats.current,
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
          slotsOn: i.slotsOn,
          toMaster: i.toMaster,
          sends: [
            for (final e in i.sends.entries)
              SendDoc(to: e.key, level: e.value.level, sidechain: e.value.sidechain),
          ],
          fx: [
            for (var k = 0; k < i.slots.length; k++)
              if (!i.slots[k].isEmpty)
                FxDoc(
                  slot: k,
                  type: i.slots[k].type,
                  name: i.slots[k].name,
                  enabled: i.slots[k].enabled,
                  mix: i.slots[k].mix,
                  params: i.slots[k].params,
                ),
          ],
        ),
    ],
    samples: {for (final e in keys.entries) e.value: e.key},
  );
}
