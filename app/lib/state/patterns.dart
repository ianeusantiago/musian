import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'history.dart';
import 'notes.dart';
import 'project_state.dart';
import 'step_props.dart';

const kMaxPatterns = 999;
const kPatternDefaultLength = kRackSteps;

/// One channel's steps and notes inside a pattern.
class PatternData {
  const PatternData({required this.steps, this.notes = const [], this.props = const {}});
  final List<bool> steps;

  /// Step index -> non-default Graph Editor properties (sparse).
  final Map<int, StepProps> props;

  StepProps propsAt(int i) => props[i] ?? kStepDefaults;

  /// Sorted by start (see [sortedNotes]).
  final List<NoteModel> notes;

  bool get isEmpty => !steps.contains(true) && notes.isEmpty && props.isEmpty;

  PatternData copyWith({List<bool>? steps, List<NoteModel>? notes, Map<int, StepProps>? props}) =>
      PatternData(
          steps: steps ?? this.steps, notes: notes ?? this.notes, props: props ?? this.props);
}

/// A pattern: name, colour, length and per-channel data keyed by the
/// channel's current id. [id] is the app's stable id (never reused); the
/// engine id may change (undo of a delete re-creates it), see [Patterns.engineId].
class PatternModel {
  const PatternModel({
    required this.id,
    required this.name,
    required this.colorIndex,
    this.length = kPatternDefaultLength,
    this.channels = const {},
  });
  final int id;
  final String name;
  final int colorIndex;
  final int length;
  final Map<int, PatternData> channels;

  bool get isEmpty => channels.values.every((d) => d.isEmpty);

  /// [channel]'s data; empty (all steps off, no notes) when it has none.
  PatternData dataFor(int channel) =>
      channels[channel] ?? PatternData(steps: List.unmodifiable(List.filled(length, false)));

  PatternModel copyWith({String? name, int? colorIndex, int? length, Map<int, PatternData>? channels}) => PatternModel(
        id: id,
        name: name ?? this.name,
        colorIndex: colorIndex ?? this.colorIndex,
        length: length ?? this.length,
        channels: channels ?? this.channels,
      );
}

class PatternsModel {
  const PatternsModel({required this.patterns, required this.current});
  final List<PatternModel> patterns;

  /// App id of the current pattern (Channel Rack, Piano Roll, PAT mode).
  final int current;

  PatternModel? byId(int id) {
    for (final p in patterns) {
      if (p.id == id) return p;
    }
    return null;
  }

  PatternModel get currentPattern => byId(current) ?? patterns.first;
}

/// Default name for app pattern [id].
String patternName(int id) => 'Pattern $id';

List<EngineNote> engineNotes(List<NoteModel> notes) => [
      for (final n in notes)
        (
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
        ),
    ];

/// Patterns (FL: the Channel Rack is shared, patterns hold the data). The
/// `apply*` methods change state and engine directly; the others are recorded
/// in [historyProvider].
class Patterns extends Notifier<PatternsModel> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);

  /// Set by [ChannelRack] (which depends on this provider, so it cannot be
  /// read from here): the current id of a channel recorded as `id`, or null
  /// when it is gone.
  int? Function(int id)? liveChannel;

  /// App id -> engine id.
  final _engineIds = <int, int>{};
  int _nextId = 2;

  @override
  PatternsModel build() {
    _engineIds
      ..clear()
      ..[1] = 1; // the engine's default pattern
    _nextId = 2;
    return PatternsModel(
      patterns: [PatternModel(id: 1, name: patternName(1), colorIndex: 0)],
      current: 1,
    );
  }

  int get currentId => state.current;

  /// Id the next created pattern takes.
  int get nextId => _nextId;

  /// Current state (for commands).
  PatternsModel get model => state;

  int engineId(int id) => _engineIds[id] ?? (throw StateError('unknown pattern $id'));
  int? engineIdOrNull(int id) => _engineIds[id];

  /// App id of engine pattern [engineId]; null when there is none.
  int? appId(int engineId) => _engineIds.entries.where((e) => e.value == engineId).firstOrNull?.key;

  void _set(List<PatternModel> patterns, {int? current}) =>
      state = PatternsModel(patterns: List.unmodifiable(patterns), current: current ?? state.current);

  void _replace(PatternModel p) => _set([for (final x in state.patterns) x.id == p.id ? p : x]);

  // ---- navigation (not recorded) ----

  bool select(int id) {
    final e = _engineIds[id];
    if (e == null || !_engine.patternSelect(e)) return false;
    if (state.current != id) _set(state.patterns, current: id);
    return true;
  }

  /// Mouse wheel over the picker: previous/next pattern in list order.
  void step(int delta) {
    final ps = state.patterns;
    final i = ps.indexWhere((p) => p.id == state.current);
    final j = (i + delta).clamp(0, ps.length - 1);
    if (j != i) select(ps[j].id);
  }

  // ---- direct edits ----

  /// Creates a pattern in the engine with [p]'s data at [index] (end when
  /// null); false when the engine refuses (999 patterns).
  bool applyCreate(PatternModel saved, {int? index}) {
    // Channel ids stored in [saved] may have been re-created since (delete +
    // undo): follow the rack's aliases and drop channels that are gone.
    final live = liveChannel;
    final p = live == null
        ? saved
        : saved.copyWith(channels: {
            for (final d in saved.channels.entries) ?live(d.key): d.value,
          });
    final e = _engine.patternCreate();
    if (e < 0) {
      ref.read(hintProvider.notifier).show('Limite de $kMaxPatterns patterns');
      return false;
    }
    _engineIds[p.id] = e;
    if (p.id >= _nextId) _nextId = p.id + 1;
    if (p.length != kPatternDefaultLength) _engine.patternSetLength(e, p.length);
    for (final d in p.channels.entries) {
      _sendData(e, d.key, d.value, null);
    }
    final list = [...state.patterns];
    list.insert((index ?? list.length).clamp(0, list.length), p);
    _set(list);
    return true;
  }

  /// Sends [d] for [channel] into engine pattern [e] ([old]: what it held).
  /// The current pattern goes through the plain setters (same effect).
  void _sendData(int e, int channel, PatternData d, PatternData? old) {
    final cur = _engineIds[state.current] == e;
    for (var i = 0; i < d.steps.length; i++) {
      final was = old != null && i < old.steps.length && old.steps[i];
      final pr = d.propsAt(i);
      if (d.steps[i] == was && pr == (old?.propsAt(i) ?? kStepDefaults)) continue;
      cur
          ? _engine.setStepEx(channel, i, d.steps[i], pr)
          : _engine.setStepExIn(e, channel, i, d.steps[i], pr);
    }
    if (d.notes.isNotEmpty || (old?.notes.isNotEmpty ?? false)) {
      final n = engineNotes(d.notes);
      cur ? _engine.setChannelNotes(channel, n) : _engine.setChannelNotesIn(e, channel, n);
    }
  }

  /// Deletes pattern [id] (engine too, which drops its clips); returns the
  /// model and its index, or null (unknown or the only pattern).
  (PatternModel, int)? applyDelete(int id) {
    final i = state.patterns.indexWhere((p) => p.id == id);
    if (i < 0 || state.patterns.length < 2) return null;
    if (!_engine.patternDelete(_engineIds[id]!)) return null;
    final m = state.patterns[i];
    _engineIds.remove(id);
    final rest = [for (final p in state.patterns) if (p.id != id) p];
    _set(rest);
    if (state.current == id) select(rest[(i - 1).clamp(0, rest.length - 1)].id);
    return (m, i);
  }

  bool applyRename(int id, String name) {
    final p = state.byId(id);
    if (p == null) return false;
    _replace(p.copyWith(name: name));
    return true;
  }

  bool applyColor(int id, int colorIndex) {
    final p = state.byId(id);
    if (p == null) return false;
    _replace(p.copyWith(colorIndex: colorIndex));
    return true;
  }

  /// Puts pattern [id] at [index] of the list.
  bool applyMove(int id, int index) {
    final p = state.byId(id);
    if (p == null || index < 0 || index >= state.patterns.length) return false;
    _set([for (final x in state.patterns) if (x.id != id) x]..insert(index, p));
    return true;
  }

  bool applyLength(int id, int steps) {
    final p = state.byId(id);
    if (p == null || !_engine.patternSetLength(_engineIds[id]!, steps)) return false;
    _replace(p.copyWith(
      length: steps,
      channels: {
        for (final e in p.channels.entries)
          e.key: e.value.copyWith(
              steps: List.unmodifiable(
                  [for (var i = 0; i < steps; i++) i < e.value.steps.length && e.value.steps[i]]),
              props: Map.unmodifiable(
                  {for (final x in e.value.props.entries) if (x.key < steps) x.key: x.value})),
      },
    ));
    return true;
  }

  /// Sets [channel]'s steps in pattern [id], sending only changed steps.
  bool applySteps(int id, int channel, List<bool> steps) {
    final p = state.byId(id);
    if (p == null) return false;
    final old = p.dataFor(channel);
    final e = _engineIds[id]!;
    for (var i = 0; i < steps.length && i < p.length; i++) {
      final was = i < old.steps.length && old.steps[i];
      if (steps[i] == was) continue;
      if (id == state.current) {
        _engine.setStepEx(channel, i, steps[i], old.propsAt(i));
      } else {
        _engine.setStepExIn(e, channel, i, steps[i], old.propsAt(i));
      }
    }
    _replace(p.copyWith(
        channels: {...p.channels, channel: old.copyWith(steps: List.unmodifiable(steps))}));
    return true;
  }

  /// Sets [channel]'s step properties in pattern [id] (sparse: default
  /// entries are dropped), sending only the changed steps.
  bool applyStepProps(int id, int channel, Map<int, StepProps> props) {
    final p = state.byId(id);
    if (p == null) return false;
    final old = p.dataFor(channel);
    final next = Map<int, StepProps>.unmodifiable(
        {for (final e in props.entries) if (!e.value.isDefault && e.key >= 0 && e.key < p.length) e.key: e.value});
    final e = _engineIds[id]!;
    for (var i = 0; i < p.length; i++) {
      final pr = next[i] ?? kStepDefaults;
      if (pr == old.propsAt(i)) continue;
      final on = i < old.steps.length && old.steps[i];
      if (id == state.current) {
        _engine.setStepEx(channel, i, on, pr);
      } else {
        _engine.setStepExIn(e, channel, i, on, pr);
      }
    }
    _replace(p.copyWith(channels: {...p.channels, channel: old.copyWith(props: next)}));
    return true;
  }

  /// Replaces [channel]'s notes in pattern [id]; false if the engine refuses.
  bool applyNotes(int id, int channel, List<NoteModel> notes) {
    final p = state.byId(id);
    if (p == null) return false;
    final sorted = sortedNotes(notes);
    final ok = id == state.current
        ? _engine.setChannelNotes(channel, engineNotes(sorted))
        : _engine.setChannelNotesIn(_engineIds[id]!, channel, engineNotes(sorted));
    if (!ok) return false;
    _replace(p.copyWith(channels: {...p.channels, channel: p.dataFor(channel).copyWith(notes: sorted)}));
    return true;
  }

  /// Removes [channel]'s data from every pattern (the engine already dropped
  /// it with the channel); returns it per pattern id.
  Map<int, PatternData> takeChannel(int channel) {
    final out = <int, PatternData>{};
    _set([
      for (final p in state.patterns)
        if (p.channels[channel] case final d?)
          () {
            out[p.id] = d;
            return p.copyWith(channels: {...p.channels}..remove(channel));
          }()
        else
          p,
    ]);
    return out;
  }

  /// Gives [channel] the data [data] (pattern id -> data) in every pattern
  /// that still exists.
  void putChannel(int channel, Map<int, PatternData> data) {
    _set([
      for (final p in state.patterns)
        if (data[p.id] case final d?)
          () {
            _sendData(_engineIds[p.id]!, channel, d, null);
            return p.copyWith(channels: {...p.channels, channel: d});
          }()
        else
          p,
    ]);
  }

  /// Back to one empty "Pattern 1" (call after the channels were removed).
  void reset() {
    final keep = state.patterns.first;
    final keepE = _engineIds[keep.id]!;
    for (final p in state.patterns.skip(1)) {
      _engine.patternDelete(_engineIds[p.id]!);
    }
    _engine.patternSelect(keepE);
    _engine.patternSetLength(keepE, kPatternDefaultLength);
    _engineIds
      ..clear()
      ..[1] = keepE;
    _nextId = 2;
    state = PatternsModel(
        patterns: [PatternModel(id: 1, name: patternName(1), colorIndex: 0)], current: 1);
  }

  /// Replays [doc]'s patterns (after [reset] and the channels' load).
  /// [channelIds] maps document channel ids to the new ones.
  void loadFrom(ProjectDocument doc, Map<int, int> channelIds) {
    PatternData data(List<bool> steps, List<NoteDoc> notes, [Map<int, StepProps> props = const {}]) =>
        PatternData(
          steps: List.unmodifiable(steps),
          props: Map.unmodifiable({for (final e in props.entries) if (!e.value.isDefault) e.key: e.value}),
          notes: sortedNotes([
            for (final n in notes)
              n.toModel(newNoteId()),
          ]),
        );
    final docs = doc.patterns.isNotEmpty
        ? [
            for (final p in doc.patterns)
              PatternModel(
                id: p.id,
                name: p.name,
                colorIndex: p.colorIndex,
                length: p.length,
                channels: {
                  for (final c in p.channels)
                    ?channelIds[c.channel]: data(c.steps, c.notes, c.props),
                },
              ),
          ]
        : [
            PatternModel(
              id: 1,
              name: patternName(1),
              colorIndex: 0,
              length: doc.patternLength.clamp(1, 512),
              channels: {
                for (final c in doc.channels)
                  ?channelIds[c.id]: data(c.steps, c.notes),
              },
            ),
          ];
    // The first reuses the kept engine pattern; the others are created.
    final first = docs.first;
    final e = _engineIds[1]!;
    _engineIds
      ..clear()
      ..[first.id] = e;
    _nextId = first.id + 1;
    _engine.patternSetLength(e, first.length);
    for (final d in first.channels.entries) {
      _sendData(e, d.key, d.value, null);
    }
    state = PatternsModel(patterns: [first], current: first.id);
    for (final p in docs.skip(1)) {
      if (_engineIds.containsKey(p.id)) continue; // duplicate id in the file
      if (!applyCreate(p)) break;
    }
    if (!select(doc.currentPattern)) select(first.id);
  }

  // ---- undoable edits ----

  String _uniqueName(String base) {
    final names = {for (final p in state.patterns) p.name};
    for (var n = 2;; n++) {
      final s = '$base #$n';
      if (!names.contains(s)) return s;
    }
  }

  /// F4: the next empty pattern after the current one, created if none.
  int? createNext() {
    final ps = state.patterns;
    final i = ps.indexWhere((p) => p.id == state.current);
    for (final p in ps.skip(i + 1)) {
      if (p.isEmpty) {
        select(p.id);
        return p.id;
      }
    }
    return create();
  }

  /// New empty pattern, selected; its id or null.
  int? create() {
    final id = _nextId;
    final cmd = _CreateCommand(this, PatternModel(id: id, name: patternName(id), colorIndex: id - 1));
    return _history.run(cmd) ? id : null;
  }

  /// Copy of [id] ("Name #2"), selected; its id or null.
  int? clone(int id) {
    final src = state.byId(id);
    if (src == null) return null;
    final nid = _nextId;
    final cmd = _CreateCommand(this, _copyOf(src, nid), label: 'Clone pattern');
    return _history.run(cmd) ? nid : null;
  }

  /// Adds [m] and selects it, as part of a larger step.
  EditCommand createCommand(PatternModel m) => _CreateCommand(this, m);

  PatternModel _copyOf(PatternModel src, int id) => PatternModel(
        id: id,
        name: _uniqueName(src.name),
        colorIndex: src.colorIndex,
        length: src.length,
        channels: {
          for (final e in src.channels.entries)
            e.key: e.value.copyWith(notes: [for (final n in e.value.notes) n.copyWith(id: newNoteId())]),
        },
      );

  bool rename(int id, String name) {
    final p = state.byId(id);
    final n = name.trim();
    if (p == null || n.isEmpty || p.name == n) return false;
    return _history.run(_RenameCommand(this, id, p.name, n));
  }

  bool setColor(int id, int colorIndex) {
    final p = state.byId(id);
    if (p == null || p.colorIndex == colorIndex) return false;
    return _history.run(_ValueCommand('Pattern colour', p.colorIndex, colorIndex, (x) => applyColor(id, x)));
  }

  /// One place up (-1) or down (1) in the list.
  bool move(int id, int by) {
    final i = state.patterns.indexWhere((p) => p.id == id), to = i + by;
    if (i < 0 || to < 0 || to >= state.patterns.length) return false;
    return _history.run(_ValueCommand('Move pattern', i, to, (x) => applyMove(id, x)));
  }

  /// Channels of [id] that have steps or notes.
  List<int> usedChannels(int id) => [
        for (final e in state.byId(id)?.channels.entries ?? const <MapEntry<int, PatternData>>[])
          if (!e.value.isEmpty) e.key,
      ];

  /// A new pattern for each channel of [channels] (id, name), with only its
  /// data, right after [id], which stays as it is.
  bool split(int id, List<(int, String)> channels) {
    final src = state.byId(id);
    if (src == null || channels.length < 2) return false;
    var next = _nextId;
    return _history.run(_SplitCommand(this, id, [
      for (final (ch, name) in channels)
        if (src.channels[ch] case final d?)
          PatternModel(
            id: next++,
            name: '${src.name} - $name',
            colorIndex: src.colorIndex,
            length: src.length,
            channels: {ch: d.copyWith(notes: [for (final n in d.notes) n.copyWith(id: newNoteId())])},
          ),
    ]));
  }

  /// Deletes [id] and its clips (undo restores both).
  bool delete(int id) => _history.run(_DeleteCommand(this, ref.read(projectProvider.notifier), id));

  /// Paints a clip of the current pattern on lane [lane] at [startFrame],
  /// as long as the pattern (one undo step).
  bool paintClip(int lane, int startFrame) =>
      _history.run(PaintPatternClipCommand(this, lane, state.current, startFrame));

  /// Clones the pattern of [clipId] for that clip only.
  bool makeUnique(int clipId) => _history.run(_MakeUniqueCommand(this, clipId));
}

final patternsProvider = NotifierProvider<Patterns, PatternsModel>(Patterns.new);

/// Bumped to ask the toolbar picker to start renaming (Patterns menu, F2).
class PatternRenameRequest extends Notifier<int> {
  @override
  int build() => 0;
  void request() => state++;
}

final patternRenameRequestProvider =
    NotifierProvider<PatternRenameRequest, int>(PatternRenameRequest.new);

class _CreateCommand implements EditCommand {
  _CreateCommand(this.pats, this.model, {this.label = 'New pattern'});
  final Patterns pats;
  final PatternModel model;
  @override
  final String label;
  int? _prev;

  @override
  bool apply(ProjectState s) {
    _prev = pats.currentId;
    if (!pats.applyCreate(model)) return false;
    pats.select(model.id);
    return true;
  }

  @override
  void revert(ProjectState s) {
    pats.applyDelete(model.id);
    if (_prev != null) pats.select(_prev!);
  }
}

class _ValueCommand implements EditCommand {
  _ValueCommand(this.label, this.from, this.to, this.set);
  @override
  final String label;
  final int from, to;
  final bool Function(int v) set;

  @override
  bool apply(ProjectState s) => set(to);

  @override
  void revert(ProjectState s) => set(from);
}

class _SplitCommand implements EditCommand {
  _SplitCommand(this.pats, this.from, this.parts);
  final Patterns pats;
  final int from;
  final List<PatternModel> parts;

  @override
  bool apply(ProjectState s) {
    final at = pats.model.patterns.indexWhere((p) => p.id == from) + 1;
    for (final (i, p) in parts.indexed) {
      if (pats.applyCreate(p, index: at + i)) continue;
      for (final x in parts.take(i)) {
        pats.applyDelete(x.id); // all or none
      }
      return false;
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    for (final x in parts.reversed) {
      pats.applyDelete(x.id);
    }
  }

  @override
  String get label => 'Split pattern';
}

class _RenameCommand implements EditCommand {
  _RenameCommand(this.pats, this.id, this.from, this.to);
  final Patterns pats;
  final int id;
  final String from, to;

  @override
  bool apply(ProjectState s) => pats.applyRename(id, to);

  @override
  void revert(ProjectState s) => pats.applyRename(id, from);

  @override
  String get label => 'Rename pattern';
}

class _DeleteCommand implements EditCommand {
  _DeleteCommand(this.pats, this.project, this.id);
  final Patterns pats;
  final ProjectState project;
  final int id;
  PatternModel? _model;
  int _index = 0;
  bool _wasCurrent = false;
  List<ClipModel> _clips = const [];

  @override
  bool apply(ProjectState s) {
    if (pats.model.byId(id) == null || pats.model.patterns.length < 2) return false;
    _wasCurrent = pats.currentId == id;
    final clips = s.patternClips(id);
    final r = pats.applyDelete(id);
    if (r == null) return false;
    _model = r.$1;
    _index = r.$2;
    s.dropPatternClips(id);
    _clips = clips;
    return true;
  }

  @override
  void revert(ProjectState s) {
    final m = _model;
    if (m == null || !pats.applyCreate(m, index: _index)) return;
    if (_wasCurrent) pats.select(m.id);
    final e = pats.engineId(m.id);
    for (final c in _clips) {
      final nid = s.addPatternClip(c.info.trackId, m.id, e, c.ticks!, muted: c.muted);
      if (nid > 0) s.alias(c.info.id, nid);
    }
  }

  @override
  String get label => 'Delete pattern';
}

class PaintPatternClipCommand implements EditCommand {
  PaintPatternClipCommand(this.pats, this.lane, this.pattern, this.start);
  final Patterns pats;
  final int lane, pattern, start;
  int? _made, _startT;

  /// Current id of the painted clip (after the last apply).
  int? made(ProjectState s) => _made == null ? null : s.resolve(_made!);

  @override
  bool apply(ProjectState s) {
    final p = pats.model.byId(pattern);
    final e = pats.engineIdOrNull(pattern);
    if (p == null || e == null || start < 0) return false;
    final track = s.ensureTrack(lane);
    _startT ??= s.ticksOf(start);
    final id = s.addPatternClip(
        track, pattern, e, (start: _startT!, length: p.length * kPatternStepTicks, offset: 0));
    if (id < 0) return false;
    if (_made == null) {
      _made = id;
    } else {
      s.alias(s.resolve(_made!), id);
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    if (_made != null) s.deleteClip(s.resolve(_made!));
  }

  @override
  String get label => 'Paint pattern clip';
}

class _MakeUniqueCommand implements EditCommand {
  _MakeUniqueCommand(this.pats, this.clipId);
  final Patterns pats;
  final int clipId;
  PatternModel? _made;
  int _from = 0;

  @override
  bool apply(ProjectState s) {
    final c = s.clipById(s.resolve(clipId));
    final src = c == null ? null : pats.model.byId(c.pattern);
    if (c == null || src == null) return false;
    _from = src.id;
    final m = _made ??= pats._copyOf(src, pats._nextId);
    if (!pats.applyCreate(m)) return false;
    if (s.setClipPattern(c.info.id, m.id, pats.engineId(m.id)) < 0) {
      pats.applyDelete(m.id);
      return false;
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    final m = _made;
    if (m == null) return;
    final e = pats.engineIdOrNull(_from);
    if (e != null) s.setClipPattern(s.resolve(clipId), _from, e);
    pats.applyDelete(m.id);
  }

  @override
  String get label => 'Make unique';
}
