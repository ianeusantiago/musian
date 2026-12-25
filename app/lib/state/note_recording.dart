import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'app_settings.dart';
import 'automation.dart' show AutoTarget;
import 'automation_recording.dart';
import 'channel_rack.dart';
import 'controller_links.dart';
import 'hint.dart';
import 'history.dart';
import 'markers.dart';
import 'midi_input.dart';
import 'notes.dart';
import 'patterns.dart';
import 'project_state.dart';
import 'recording.dart';
import 'typing_piano.dart' show kSelectChannelHint;

const kRecordSettings = 'record';
const kWaitHint = 'Toque uma nota para começar a gravar';
const kMaxPatternSteps = 512;

/// Input quantise: grid in ticks and its name.
const kQuantizeGrids = [
  (0, 'Desligado'),
  (96, '1/4'),
  (48, '1/8'),
  (24, '1/16'),
  (12, '1/32'),
  (32, '1/8 tercina'),
  (16, '1/16 tercina'),
];

@immutable
class NoteRecordingState {
  const NoteRecordingState({
    this.notes = true,
    this.automation = true,
    this.audio = true,
    this.replace = false,
    this.quantize = 0,
    this.wait = false,
    this.loop = true,
    this.waiting = false,
  });

  /// What a recording takes.
  final bool notes, automation, audio;

  /// Notes under the recorded stretch go (else the take is merged over them).
  final bool replace;

  /// Grid of [kQuantizeGrids], in ticks.
  final int quantize;

  /// Play waits for the first note.
  final bool wait;

  /// Every pass of the loop adds to the take; off: it ends at the first wrap.
  final bool loop;

  /// Play was pressed and no note has come yet.
  final bool waiting;
}

/// A note played: where it began and how long it was held.
class _Played {
  _Played(this.on, this.patternId, this.patternTicks);
  final MidiEvent on;

  /// App pattern of a PAT note (null: SONG or stopped) and its length then.
  final int? patternId;
  final int patternTicks;
  int endClock = -1;

  /// Ticks from on to off.
  double length = 0;
}

typedef _Mark = ({MidiEvent e, int? patternId});

/// What one recording pass heard.
class NoteTake {
  NoteTake._(this.waited);

  /// It began at a note: what came before the song started belongs to it.
  final bool waited;
  /// Controls moved, for [AutomationRecorder].
  final moves = <AutoTarget, RecordedMoves>{};
  final _marks = <_Mark>[];
  final _notes = <_Played>[];
  int _pass = -1;
  bool _closed = false;
  bool _abandoned = false;

  MidiEvent? get _start => _marks.where((m) => m.e.state == MidiEventState.playing).firstOrNull?.e;
}

/// Turns the notes the engine stamped into the notes of patterns: those of a
/// recording pass (see [Recording]) and, on request, those played without one.
class NoteRecording extends Notifier<NoteRecordingState> {
  static const _recentSeconds = 300;

  EngineApi get _engine => ref.read(engineProvider);
  ProjectState get _project => ref.read(projectProvider.notifier);
  Patterns get _pats => ref.read(patternsProvider.notifier);
  ChannelRack get _rack => ref.read(channelRackProvider.notifier);
  MidiInputs get _inputs => ref.read(midiInputsProvider.notifier);

  /// The pass running, and the one that ended but still gets its last events.
  NoteTake? _take, _ending;

  /// Notes held, by [MidiEvent.note].
  final _open = <int, _Played>{};

  /// Played outside a recording, oldest first.
  final _recent = <_Played>[];
  int _clock = 0;
  bool _waiting = false, _waited = false;

  @override
  NoteRecordingState build() {
    final inputs = _inputs..addListener(_event);
    final project = _project..holdPlay = _hold;
    ref.onDispose(() {
      inputs.removeListener(_event);
      project.holdPlay = null;
    });
    ref.listen(appSettingsProvider.select((s) => s.sections[kRecordSettings]), (_, _) {
      state = _read();
      _send();
    });
    final s = _read();
    _send(s);
    return s;
  }

  NoteRecordingState _read() {
    final s = ref.read(appSettingsProvider);
    bool on(String key, bool fallback) => s.get(kRecordSettings, key, fallback);
    final q = s.get(kRecordSettings, 'quantize', 0);
    return NoteRecordingState(
      notes: on('notes', true),
      automation: on('automation', true),
      audio: on('audio', true),
      replace: on('replace', false),
      quantize: kQuantizeGrids.any((g) => g.$1 == q) ? q : 0,
      wait: on('wait', false),
      loop: on('loop', true),
      waiting: _waiting,
    );
  }

  void _send([NoteRecordingState? s]) {
    s ??= state;
    _engine.setRecordNotes(s.notes || s.automation);
    _engine.setRecordAudio(s.audio);
  }

  void _set(String key, Object value) => ref.read(appSettingsProvider.notifier).set(kRecordSettings, key, value);

  void setKinds({bool? notes, bool? automation, bool? audio}) {
    if (notes != null) _set('notes', notes);
    if (automation != null) _set('automation', automation);
    if (audio != null) _set('audio', audio);
  }

  void setReplace(bool on) => _set('replace', on);
  void setQuantize(int ticks) => _set('quantize', ticks);
  void setLoop(bool on) => _set('loop', on);
  void setWait(bool on) {
    if (!on) _setWaiting(false);
    _set('wait', on);
  }

  // ---- the pass ----

  void _setWaiting(bool on) {
    if (_waiting == on) return;
    _waiting = on;
    _inputs.keepPolling(#wait, on);
    state = _read();
    final hint = ref.read(hintProvider.notifier);
    if (on) {
      hint.show(kWaitHint, duration: const Duration(minutes: 10));
    } else if (ref.read(hintProvider) == kWaitHint) {
      hint.clear();
    }
  }

  /// Asked by Play. True: it has to wait for a note, or gave up waiting.
  bool _hold() {
    _inputs.poll(); // what was played before is not of this pass
    if (_waited) return false;
    if (_waiting) {
      _setWaiting(false);
      return true;
    }
    if (!state.wait || !state.notes || !ref.read(recordingProvider).record) return false;
    _setWaiting(true);
    return true;
  }

  /// Record was turned off: nothing to wait for.
  void stopWaiting() => _setWaiting(false);

  /// Play began with Record on.
  void begin() {
    _close(_ending);
    _ending = null;
    _take = state.notes || state.automation ? NoteTake._(_waited) : null;
    _inputs.keepPolling(#record, _take != null);
  }

  /// The pass that takes the controls moved now, if any.
  NoteTake? get automationTake => state.automation && _engine.recordState() == 2 ? _take : null;

  /// The pass is over: its last events may still come. Give it to [settle].
  NoteTake? end() {
    final t = _take;
    if (t == null) return null;
    _take = null;
    if (t.waited) ref.read(recordingProvider.notifier).allowCountIn(true);
    return _ending = t;
  }

  /// Waits (shortly) until every note of [t] ended.
  Future<void> settle(NoteTake t) async {
    if (!t._abandoned) _inputs.poll();
    ref.read(controllerLinksProvider.notifier).endGesture(); // its step comes before this one
    for (var i = 0; i < 25 && !t._closed && t._notes.any((n) => n.endClock < 0); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (!ref.mounted) return;
      _inputs.poll();
    }
    _close(t);
    if (identical(_ending, t)) _ending = null;
    if (_take == null) _inputs.keepPolling(#record, false);
  }

  /// New/Open: nothing heard so far reaches the next project.
  void abandon() {
    _setWaiting(false);
    for (final t in [_take, _ending]) {
      t?._abandoned = true;
    }
    _take = _ending = null;
    _inputs.poll();
    _open.clear();
    _recent.clear();
    _inputs.keepPolling(#record, false);
  }

  void _close(NoteTake? t, [int? clock]) {
    if (t == null || t._closed) return;
    t._closed = true;
    for (final n in t._notes) {
      if (n.endClock < 0) _end(n, clock ?? _clock);
    }
  }

  // ---- events ----

  void _event(MidiEvent e) {
    _clock = math.max(_clock, e.clock);
    switch (e.type) {
      case MidiEventType.transport:
        _mark(e);
      case MidiEventType.noteOn:
        _noteOn(e);
      case MidiEventType.noteOff:
        final n = _open[e.note];
        if (n != null) _end(n, e.clock);
      case MidiEventType.lost:
        for (final n in [..._open.values]) {
          _end(n, e.clock);
        }
      default:
    }
  }

  void _mark(MidiEvent e) {
    final t = _take ?? _ending;
    if (t == null || t._closed) return;
    t._marks.add((e: e, patternId: _pats.appId(e.pattern)));
    if (e.state != MidiEventState.playing) return;
    if (t._pass < 0) {
      t._pass = e.pass;
    } else if (e.pass != t._pass && !state.loop && identical(t, _take)) {
      _close(t, e.clock);
      ref.read(recordingProvider.notifier).toggleRecord(); // the ticker collects
    }
  }

  void _noteOn(MidiEvent e) {
    if (e.channel == 0) {
      if (_take != null && state.notes) ref.read(hintProvider.notifier).show(kSelectChannelHint);
      return;
    }
    if (_waiting) {
      _setWaiting(false);
      _waited = true;
      ref.read(recordingProvider.notifier).allowCountIn(false); // the note is the start
      _project.togglePlay();
      _waited = false;
    }
    final id = _pats.appId(e.pattern);
    final n = _open[e.note] = _Played(e, id, (_pats.model.byId(id ?? 0)?.length ?? 0) * kPatternStepTicks);
    final t = _take ?? _ending;
    if (t != null && !t._closed && state.notes && (e.state != MidiEventState.stopped || t.waited && t._start == null)) {
      t._notes.add(n);
    } else {
      _recent.add(n);
      _recent.removeWhere((x) => x.on.clock < _clock - _recentSeconds * ref.read(projectProvider).sampleRate);
    }
  }

  void _end(_Played n, int clock) {
    _open.remove(n.on.note);
    n.endClock = math.max(clock, n.on.clock);
    n.length = _ticks(n.on, n.endClock - n.on.clock);
  }

  /// Ticks that [frames] from where [e] was heard take.
  double _ticks(MidiEvent e, int frames) => e.pattern > 0 || e.state != MidiEventState.playing
      ? _project.tickAt(frames)
      : _project.ticksFrom(e.frame, frames);

  // ---- into the project ----

  /// The edits that put what [t] heard into the project as it is now.
  List<EditCommand> commands(NoteTake t) {
    final start = t._start;
    if (t._abandoned || start == null) return const [];
    return [..._noteCommands(t, start), ...ref.read(automationRecorderProvider).commands(t.moves, start.tick)];
  }

  List<EditCommand> _noteCommands(NoteTake t, MidiEvent start) {
    final placed = <({_Played n, double tick, double length})>[];
    for (final n in t._notes) {
      if (_rack.byId(_rack.resolve(n.on.channel)) == null) continue;
      if (n.on.state == MidiEventState.stopped) {
        placed.add((n: n, tick: start.tick, length: n.length));
      } else if (n.on.state == MidiEventState.beforeStart) {
        final early = start.tick - n.on.tick;
        if (n.length > early) {
          placed.add((n: n, tick: start.tick, length: n.length - early));
        } else if (early <= kStepTicks) {
          placed.add((n: n, tick: start.tick, length: n.length));
        }
      } else {
        placed.add((n: n, tick: n.on.tick, length: n.length));
      }
    }
    if (placed.isEmpty) return const [];

    int snap(double tick) {
      final q = state.quantize;
      return math.max(0, q > 0 ? (tick / q).round() * q : tick.round());
    }

    NoteModel model(_Played n, int at, double length, int patternTicks) => NoteModel(
          id: newNoteId(),
          start: at,
          length: math.max(1, math.min(length.round(), math.max(1, patternTicks))),
          pitch: n.on.data,
          velocity: n.on.value.clamp(0.0, 1.0),
        );

    final parts = _Parts();
    final song = <({_Played n, int tick, double length})>[];
    for (final p in placed) {
      if (start.pattern == 0) {
        song.add((n: p.n, tick: snap(p.tick), length: p.length));
        continue;
      }
      // A note before the start has the pattern the start had.
      final id = p.n.patternId ?? _patternOf(t, start);
      var at = snap(p.tick);
      final len = p.n.patternTicks > 0 ? p.n.patternTicks : (_pats.model.byId(id ?? 0)?.length ?? 16) * kStepTicks;
      if (at >= len) at -= len;
      final note = model(p.n, at, p.length, len);
      final ch = _rack.resolve(p.n.on.channel);
      if (id != null && _pats.model.byId(id) != null) {
        parts.add(id, ch, note);
      } else {
        parts.addNew(('gone', id), len ~/ kStepTicks, null, ch, note);
      }
    }
    _song(song, parts, model);

    final out = <EditCommand>[];
    var nextId = _pats.nextId;
    for (final p in parts.fresh.values) {
      final id = nextId++;
      out.add(_pats.createCommand(PatternModel(
        id: id,
        name: patternName(id),
        colorIndex: id - 1,
        length: p.steps,
        channels: {
          for (final e in p.notes.entries)
            e.key: PatternData(
                steps: List.unmodifiable(List.filled(p.steps, false)), notes: mergeNotes(const [], e.value)),
        },
      )));
      if (p.at case final at?) out.add(_AddClipCommand(_pats, id, at, p.steps * kStepTicks));
    }
    for (final e in parts.old.entries) {
      final (id, ch) = e.key;
      final before = _pats.model.byId(id)!.dataFor(ch).notes;
      final cut = state.replace ? _covered(t, id) : const <(double, double)>[];
      out.add(_rack.notesCommand(id, ch, before, mergeNotes(before, e.value, cut: cut)));
    }
    return out;
  }

  static int? _patternOf(NoteTake t, MidiEvent e) => t._marks.firstWhere((m) => identical(m.e, e)).patternId;

  /// SONG notes: into the pattern clip under each, else into new patterns.
  void _song(List<({_Played n, int tick, double length})> notes, _Parts parts,
      NoteModel Function(_Played, int, double, int) model) {
    final bare = <({_Played n, int tick, double length})>[];
    for (final x in notes) {
      final ch = _rack.resolve(x.n.on.channel);
      final clip = _clipUnder(x.tick, ch);
      if (clip == null) {
        bare.add(x);
        continue;
      }
      final ticks = _pats.model.byId(clip.pattern)!.length * kStepTicks;
      final g = clip.ticks!;
      parts.add(clip.pattern, ch, model(x.n, (x.tick - g.start + g.offset) % ticks, x.length, ticks));
    }
    if (bare.isEmpty) return;
    bare.sort((a, b) => a.tick.compareTo(b.tick));
    final bars = ref.read(markersProvider.notifier).bars;
    // As few patterns as their longest length allows, whole bars each.
    for (var i = 0; i < bare.length;) {
      final from = bars.barStart(bars.barAt(bare[i].tick));
      var to = from, j = i;
      for (; j < bare.length; j++) {
        final end = bars.barStart(bars.barAt(bare[j].tick) + 1);
        if (j > i && end - from > kMaxPatternSteps * kStepTicks) break;
        to = end;
      }
      final steps = ((to - from) / kStepTicks).ceil().clamp(1, kMaxPatternSteps);
      for (; i < j; i++) {
        final x = bare[i];
        parts.addNew(from, steps, from, _rack.resolve(x.n.on.channel),
            model(x.n, x.tick - from, x.length, steps * kStepTicks));
      }
    }
  }

  /// The pattern clip that takes a note of [channel] at song [tick]: of the
  /// current pattern, else of one the channel plays in, else any.
  ClipModel? _clipUnder(int tick, int channel) {
    ClipModel? best;
    var rank = 0;
    for (final t in ref.read(projectProvider).tracks) {
      for (final c in t.clips) {
        final g = c.ticks;
        final p = c.isPattern ? _pats.model.byId(c.pattern) : null;
        if (g == null || p == null || tick < g.start || tick >= g.start + g.length) continue;
        final r = p.id == _pats.currentId ? 3 : !p.dataFor(channel).isEmpty ? 2 : 1;
        if (r > rank) (best, rank) = (c, r);
      }
    }
    return best;
  }

  /// Stretches of pattern [id] (ticks in it) that played during [t].
  List<(double, double)> _covered(NoteTake t, int id) {
    final len = _pats.model.byId(id)!.length * kStepTicks.toDouble();
    final out = <(double, double)>[];
    void add(double from, double ticks) {
      if (ticks >= len) return out.add((0, len));
      final a = from % len;
      out.add((a, math.min(len, a + ticks)));
      if (a + ticks > len) out.add((0, a + ticks - len));
    }

    for (final (i, m) in t._marks.indexed) {
      if (m.e.state != MidiEventState.playing) continue;
      final end = i + 1 < t._marks.length ? t._marks[i + 1].e.clock : _clock;
      final ticks = _ticks(m.e, math.max(0, end - m.e.clock));
      if (m.e.pattern > 0) {
        if (m.patternId == id) add(m.e.tick, ticks);
        continue;
      }
      for (final c in _project.patternClips(id)) {
        final g = c.ticks!;
        final a = math.max(m.e.tick, g.start.toDouble());
        final b = math.min(m.e.tick + ticks, (g.start + g.length).toDouble());
        if (b > a) add(a - g.start + g.offset, b - a);
      }
    }
    return out;
  }

  // ---- played without recording ----

  bool get canRecover => _recent.any((n) => _rack.byId(_rack.resolve(n.on.channel)) != null);

  /// Puts what was played in the last minutes, outside a recording, into the
  /// current pattern: where it was heard if that pattern was playing, else from
  /// the pattern's start on.
  bool recover() {
    _inputs.poll();
    final list = [for (final n in _recent) if (_rack.byId(_rack.resolve(n.on.channel)) != null) n];
    if (list.isEmpty) return false;
    final p = _pats.model.currentPattern;
    double held(_Played n) => n.endClock < 0 ? _ticks(n.on, _clock - n.on.clock) : n.length;
    final add = <int, List<NoteModel>>{};
    void put(_Played n, int start, int max) => (add[_rack.resolve(n.on.channel)] ??= []).add(NoteModel(
        id: newNoteId(),
        start: start,
        length: held(n).round().clamp(1, max),
        pitch: n.on.data,
        velocity: n.on.value.clamp(0.0, 1.0)));

    final ticks = p.length * kStepTicks;
    var steps = p.length;
    if (list.every((n) => n.on.state == MidiEventState.playing && n.patternId == p.id)) {
      for (final n in list) {
        put(n, n.on.tick.round() % ticks, ticks);
      }
    } else {
      // The last ones that fit in the longest pattern.
      const most = kMaxPatternSteps * kStepTicks;
      final last = list.last.on.clock;
      final fit = [for (final n in list) if (_project.tickAt(last - n.on.clock) < most) n];
      for (final n in fit) {
        put(n, _project.tickAt(n.on.clock - fit.first.on.clock).round().clamp(0, most - 1), most);
      }
      final need = add.values.expand((x) => x).fold(0, (m, n) => math.max(m, n.start)) ~/ kStepTicks + 1;
      if (need > steps) steps = math.min(kMaxPatternSteps, (need / 16).ceil() * 16);
    }
    final ok = ref.read(historyProvider.notifier).run(CompoundCommand('Recuperar notas', [
          if (steps != p.length) _LengthCommand(_pats, p.id, p.length, steps),
          for (final e in add.entries)
            _rack.notesCommand(p.id, e.key, p.dataFor(e.key).notes, mergeNotes(p.dataFor(e.key).notes, e.value)),
        ]));
    if (ok) _recent.clear();
    return ok;
  }
}

final noteRecordingProvider = NotifierProvider<NoteRecording, NoteRecordingState>(NoteRecording.new);

/// [old] without what starts in [cut], with [add] over it: the later of two
/// notes with one pitch and start stays.
List<NoteModel> mergeNotes(List<NoteModel> old, List<NoteModel> add, {List<(double, double)> cut = const []}) {
  final by = <(int, int), NoteModel>{for (final n in add) (n.start, n.pitch): n};
  return sortedNotes([
    for (final n in old)
      if (!by.containsKey((n.start, n.pitch)) && !cut.any((c) => n.start >= c.$1 && n.start < c.$2)) n,
    ...by.values,
  ]);
}

typedef _Fresh = ({int steps, int? at, Map<int, List<NoteModel>> notes});

/// Notes by where they go: a pattern and channel, or a pattern to be made.
class _Parts {
  final old = <(int, int), List<NoteModel>>{};
  final fresh = <Object, _Fresh>{};
  void add(int pattern, int channel, NoteModel n) => (old[(pattern, channel)] ??= []).add(n);

  /// [at]: song tick of its clip, null for none.
  void addNew(Object key, int steps, int? at, int channel, NoteModel n) =>
      ((fresh[key] ??= (steps: steps, at: at, notes: {})).notes[channel] ??= []).add(n);
}

/// A clip of [pattern] at song tick [at], on the first lane with room.
class _AddClipCommand implements EditCommand {
  _AddClipCommand(this.pats, this.pattern, this.at, this.length);
  final Patterns pats;
  final int pattern, at, length;
  int? _lane, _made;

  static int _freeLane(ProjectState s, int from, int to) {
    final tracks = s.tracks;
    for (final (i, t) in tracks.indexed) {
      if (!t.locked && !t.clips.any((c) => s.startTick(c) < to && s.endTick(c) > from)) return i;
    }
    return tracks.length;
  }

  @override
  bool apply(ProjectState s) {
    final e = pats.engineIdOrNull(pattern);
    if (e == null) return false;
    final track = s.ensureTrack(_lane ??= _freeLane(s, at, at + length));
    final id = s.addPatternClip(track, pattern, e, (start: at, length: length, offset: 0));
    if (id < 0) return false;
    if (_made case final m?) {
      s.alias(s.resolve(m), id);
    } else {
      _made = id;
    }
    return true;
  }

  @override
  void revert(ProjectState s) {
    if (_made case final m?) s.deleteClip(s.resolve(m));
  }

  @override
  String get label => 'Gravar';
}

class _LengthCommand implements EditCommand {
  _LengthCommand(this.pats, this.id, this.from, this.to);
  final Patterns pats;
  final int id, from, to;

  @override
  bool apply(ProjectState s) => pats.applyLength(id, to);

  @override
  void revert(ProjectState s) => pats.applyLength(id, from);

  @override
  String get label => 'Recuperar notas';
}
