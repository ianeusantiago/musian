import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'app_settings.dart';
import 'automation_recording.dart';
import 'channel_rack.dart';
import 'controller_links.dart';
import 'hint.dart';
import 'history.dart';
import 'markers.dart';
import 'midi_input.dart';
import 'notes.dart';
import 'patterns.dart';
import 'mixer.dart';
import 'project_state.dart';
import 'recorded_controls.dart';
import 'recording.dart';
import 'typing_piano.dart' show kSelectChannelHint;

const kRecordSettings = 'record';
const kWaitHint = 'Toque uma nota para começar a gravar';
const kMaxPatternSteps = 512;
const kNotesLostHint = 'O computador não acompanhou: algumas notas se perderam';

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
  _Played(this.on, this.patternId, this.patternTicks, this.framesPerTick, this.time);
  final MidiEvent on;

  /// App pattern of a PAT note (null: SONG or stopped) and its length then.
  final int? patternId;
  final int patternTicks;

  /// Of the project's tempo then.
  final double framesPerTick;
  final DateTime time;
  int endClock = -1;

  /// Ticks from on to off.
  double length = 0;

  bool get playing => on.state == MidiEventState.playing;
}

/// Notes played outside a recording with no long pause between them.
class PlayedPhrase {
  PlayedPhrase._(this._notes);
  final List<_Played> _notes;
  int get count => _notes.length;
  DateTime get time => _notes.last.time;
  int get lowest => _notes.map((n) => n.on.data).reduce(math.min);
  int get highest => _notes.map((n) => n.on.data).reduce(math.max);
}

typedef _Mark = ({MidiEvent e, int? patternId});

/// What one recording pass heard.
class NoteTake {
  NoteTake._(this.waited, this.controls);

  /// It began at a note: what came before the song started belongs to it.
  final bool waited;

  /// The song played in it, not only a count-in.
  bool get began => _start != null;

  /// Every control moved.
  final RecordedControls controls;
  final _marks = <_Mark>[];
  final _notes = <_Played>[];

  /// Frames per tick from each clock on.
  final _tempo = <(int, double)>[];
  int _pass = -1;

  /// The recording ended at this clock, with the song still playing.
  int? _endClock;
  bool _closed = false;
  bool _abandoned = false;

  /// Where the song began; if that was lost, its first note.
  MidiEvent? get _start =>
      _marks.where((m) => m.e.state == MidiEventState.playing).firstOrNull?.e ??
      _notes.where((n) => n.playing).firstOrNull?.on;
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
    final project = _project
      ..holdPlay = _hold
      ..onStop = stopWaiting;
    ref.onDispose(() {
      inputs.removeListener(_event);
      project
        ..holdPlay = null
        ..onStop = null;
    });
    ref.listen(projectProvider.select((p) => p.bpm), (_, _) => _take?._tempo.add((_nowClock(_take!), _fpt)));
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
    _inputs.poll(); // it was played before this
    if (notes != null) _set('notes', notes);
    if (automation != null) _set('automation', automation);
    if (audio != null) _set('audio', audio);
    if (audio ?? false) ref.read(recordingProvider.notifier).checkFolder();
  }

  void setReplace(bool on) => _set('replace', on);
  void setQuantize(int ticks) => _set('quantize', ticks);
  void setLoop(bool on) => _set('loop', on);
  void toggleWait() {
    final on = !state.wait;
    setWait(on);
    ref.read(hintProvider.notifier).show('Esperar tocar para gravar: ${on ? 'ligado' : 'desligado'}');
  }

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

  void stopWaiting() => _setWaiting(false);

  /// Record was turned off: there is nothing to wait for, and a running pass
  /// ends here.
  void recordOff() {
    stopWaiting();
    final t = _take;
    if (t == null || t._endClock != null) return;
    _inputs.poll(); // it was played before this
    t._endClock ??= _nowClock(t);
  }

  double get _fpt => 1 / _project.tickAt(1);

  /// The clock of what the engine plays now.
  int _nowClock(NoteTake t) {
    final e = t._marks.lastOrNull?.e;
    final d = e == null || e.state != MidiEventState.playing ? 0 : _engine.position - e.frame;
    return math.max(_clock, (e?.clock ?? 0) + math.max(0, d));
  }

  /// Play began with Record on.
  void begin() {
    _close(_ending);
    _ending = null;
    if (!state.notes && !state.automation && !state.audio) return;
    final t = _take = NoteTake._(_waited, RecordedControls(ref)).._tempo.add((0, _fpt));
    ref.read(historyProvider.notifier).capture = t.controls;
    _inputs.keepPolling(#record, true);
  }

  /// The pass that takes the controls moved now, if any.
  NoteTake? get automationTake => state.automation && _engine.recordState() == 2 ? _take : null;

  /// The pass is over: its last events may still come. Give it to [settle].
  NoteTake? end() {
    final t = _take;
    if (t == null) return null;
    _inputs.poll(); // what was turned before this is of the pass
    _endGestures();
    t.controls.freeze();
    ref.read(historyProvider.notifier).endCapture();
    if (ref.read(projectProvider).isPlaying) t._endClock ??= _nowClock(t);
    _take = null;
    if (t.waited) ref.read(recordingProvider.notifier).allowCountIn(true);
    return _ending = t;
  }

  /// Makes steps of the controls the user still holds.
  void _endGestures() {
    ref.read(mixerProvider.notifier).endDrags();
    _rack.endKnobDrag();
    ref.read(controllerLinksProvider.notifier).endGesture();
  }

  /// Waits (shortly) until every note of [t] ended.
  Future<void> settle(NoteTake t) async {
    if (!t._abandoned) _inputs.poll();
    for (var i = 0; i < 25 && !t._closed && t._notes.any((n) => n.endClock < 0); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (!ref.mounted) return;
      _inputs.poll();
    }
    _close(t);
    if (identical(_ending, t)) _ending = null;
    if (_take == null) _inputs.keepPolling(#record, false);
  }

  /// Puts all that [t] heard into one step, with [first] (already in the
  /// project). With [place] off, or when the step is refused, only the controls
  /// get one. A control moved since [end] stays where it is.
  Future<void> commit(NoteTake t, {List<EditCommand> first = const [], bool place = true}) async {
    final history = ref.read(historyProvider.notifier);
    if (history.busy) await history.settled();
    if (!ref.mounted || !history.ended.contains(t.controls)) return; // abandoned
    history.closeTurn();
    final moved = t.controls.close(place: place), alone = place ? t.controls.close(place: false).step : moved.step;
    if (!place) {
      _keep(t._notes);
    } else {
      final parts = [
        ?moved.step,
        ...first,
        ..._notesOf(t),
        ...ref.read(automationRecorderProvider).commands(moved.moves),
      ];
      final step = CompoundCommand('Gravar', parts);
      final some = parts.length > 1 || parts.isNotEmpty && (moved.step?.changes ?? true);
      if (!some || _run(t, step, moved.step)) return;
      _keep(t._notes);
    }
    if (alone != null && alone.changes) _run(t, alone, alone);
  }

  /// Runs [step] of [t], which sets [controls]. Passes that began after it are
  /// not changed by it.
  bool _run(NoteTake t, EditCommand step, ControlsCommand? controls) {
    final history = ref.read(historyProvider.notifier);
    final (ended, capture) = (history.ended, history.capture);
    var ok = false;
    void Function() run = () => ok = history.run(step);
    for (final RecordedControls later in history.captures.cast()) {
      final inner = run;
      if (later != t.controls) run = () => later.rebase(inner, controls?.ids ?? const {});
    }
    history
      ..ended = []
      ..capture = null;
    t.controls.keepHeld(run);
    history
      ..ended = ended
      ..capture = capture;
    return ok;
  }

  /// Notes that no recording took can still be recovered.
  void _keep(List<_Played> notes) {
    _recent
      ..addAll(notes)
      ..sort((a, b) => a.on.clock.compareTo(b.on.clock));
    notes.clear();
  }

  /// [t] is over whatever happened to it.
  void release(NoteTake t) {
    _close(t);
    if (identical(_ending, t)) _ending = null;
    if (_take == null) _inputs.keepPolling(#record, false);
    ref.read(historyProvider.notifier).ended.remove(t.controls);
  }

  /// New/Open: nothing heard so far reaches the next project.
  void abandon() {
    _setWaiting(false);
    ref.read(historyProvider.notifier)
      ..capture = null
      ..ended.clear();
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
        ref.read(hintProvider.notifier).show(kNotesLostHint);
      default:
    }
  }

  void _mark(MidiEvent e) {
    final t = _take ?? _ending;
    if (t == null || t._closed || t._endClock != null) return;
    if (e.state == MidiEventState.playing) {
      if (t._pass < 0) {
        t._pass = e.pass;
      } else if (e.pass != t._pass && !state.loop && identical(t, _take)) {
        t._endClock = e.clock;
        _close(t, e.clock);
        // The ticker collects.
        if (ref.read(recordingProvider).record) ref.read(recordingProvider.notifier).toggleRecord();
        return;
      }
    }
    t._marks.add((e: e, patternId: _pats.appId(e.pattern)));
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
      if (!ref.read(projectProvider).isPlaying) { // refused: the last take is still being written
        ref.read(recordingProvider.notifier).allowCountIn(true);
        return;
      }
    }
    final id = _pats.appId(e.pattern);
    final n = _open[e.note] = _Played(
        e, id, (_pats.model.byId(id ?? 0)?.length ?? 0) * kPatternStepTicks, _fpt, DateTime.now());
    final t = _take ?? _ending;
    if (t != null && !t._closed && t._endClock == null && state.notes && (e.state != MidiEventState.stopped || t.waited && t._start == null)) {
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

  /// The edits that put the notes of [t] into the patterns as they are now.
  List<EditCommand> _notesOf(NoteTake t) {
    final start = t._start;
    if (start == null) return const [];
    final placed = <_Placed>[];
    void place(_Played n, double tick, double length) {
      final q = state.quantize;
      placed.add((
        n: n,
        channel: _rack.resolve(n.on.channel),
        tick: math.max(0, q > 0 ? (tick / q).round() * q : tick.round()),
        length: math.max(1, length.round()),
      ));
    }

    for (final n in t._notes) {
      if (_rack.byId(_rack.resolve(n.on.channel)) == null) continue;
      if (n.on.state == MidiEventState.stopped) {
        place(n, start.tick, n.length);
      } else if (n.on.state == MidiEventState.beforeStart) {
        final early = start.tick - n.on.tick;
        if (n.length > early) {
          place(n, start.tick, n.length - early);
        } else if (early <= kStepTicks) {
          place(n, start.tick, n.length);
        }
      } else {
        place(n, n.on.tick, n.length);
      }
    }
    if (placed.isEmpty) return const [];
    return start.pattern == 0 ? _intoSong(t, placed) : _intoPatterns(t, start, placed);
  }

  static NoteModel _model(_Placed p, int at, int longest) => NoteModel(
        id: newNoteId(),
        start: at,
        length: p.length.clamp(1, math.max(1, longest)),
        pitch: p.n.on.data,
        velocity: p.n.on.value.clamp(0.0, 1.0),
      );

  /// PAT: each into the pattern that played. One that is gone, or too short now
  /// for them, is left alone and its notes get a new pattern.
  List<EditCommand> _intoPatterns(NoteTake t, MidiEvent start, List<_Placed> placed) {
    // A note before the start has the pattern the start had.
    final first = t._marks.where((m) => identical(m.e, start)).firstOrNull?.patternId ?? _pats.appId(start.pattern);
    final by = <int?, List<(_Placed, int, int)>>{};
    for (final p in placed) {
      final id = p.n.patternId ?? first;
      final len = p.n.patternTicks > 0 ? p.n.patternTicks : (_pats.model.byId(id ?? 0)?.length ?? 16) * kStepTicks;
      (by[id] ??= []).add((p, p.tick >= len ? p.tick - len : p.tick, len));
    }
    final out = <EditCommand>[];
    var made = 0;
    by.forEach((id, list) {
      final p = _pats.model.byId(id ?? 0);
      final notes = <int, List<NoteModel>>{};
      for (final (x, at, len) in list) {
        (notes[x.channel] ??= []).add(_model(x, at, len));
      }
      if (p != null && list.every((x) => x.$2 < p.length * kStepTicks)) {
        out.addAll(_merge(p, notes, state.replace ? _covered(t, p) : const []));
      } else {
        out.addAll(_fresh(made++, list.first.$3 ~/ kStepTicks, notes));
      }
    });
    return out;
  }

  List<EditCommand> _merge(PatternModel p, Map<int, List<NoteModel>> notes, List<(double, double)> cut) => [
        for (final e in notes.entries)
          _rack.notesCommand(
              p.id, e.key, p.dataFor(e.key).notes, mergeNotes(p.dataFor(e.key).notes, e.value, cut: cut)),
      ];

  /// A new pattern with [notes], the [index]th of its step; with [at], a clip
  /// of it there.
  List<EditCommand> _fresh(int index, int steps, Map<int, List<NoteModel>> notes, {int? at, String? name}) {
    final id = _pats.nextId + index;
    return [
      _pats.createCommand(PatternModel(
        id: id,
        name: name ?? patternName(id),
        colorIndex: id - 1,
        length: steps,
        channels: {
          for (final e in notes.entries)
            e.key: PatternData(
                steps: List.unmodifiable(List.filled(steps, false)), notes: mergeNotes(const [], e.value)),
        },
      )),
      if (at != null) _AddClipCommand(_pats, id, at, steps * kStepTicks),
    ];
  }

  /// SONG: a take that fits in one pass of one clip of the selected pattern
  /// goes into it; any other gets a pattern of its own, where it was played.
  List<EditCommand> _intoSong(NoteTake t, List<_Placed> placed) {
    final from = placed.map((p) => p.tick).reduce(math.min);
    final to = placed.map((p) => p.tick + p.length).reduce(math.max);
    final p = _pats.model.currentPattern;
    final ticks = p.length * kStepTicks;
    for (final track in ref.read(projectProvider).tracks) {
      for (final c in track.clips) {
        final g = c.ticks;
        if (g == null || c.pattern != p.id || c.muted || track.mute) continue;
        if (from < g.start || to > g.start + g.length) continue;
        final pass = (from - g.start + g.offset) ~/ ticks * ticks - g.offset + g.start; // where it starts
        if (to > pass + ticks) continue;
        final notes = <int, List<NoteModel>>{};
        for (final x in placed) {
          (notes[x.channel] ??= []).add(_model(x, x.tick - pass, ticks));
        }
        final a = math.max(pass, g.start).toDouble(), b = math.min(pass + ticks, g.start + g.length).toDouble();
        return _merge(p, notes, [
          if (state.replace)
            for (final (x, y) in _stretches(t))
              if (math.min(y, b) > math.max(x, a)) (math.max(x, a) - pass, math.min(y, b) - pass),
        ]);
      }
    }
    placed.sort((a, b) => a.tick.compareTo(b.tick));
    final bars = ref.read(markersProvider.notifier).bars;
    final names = {for (final p in _pats.model.patterns) p.name};
    final out = <EditCommand>[];
    var made = 0, number = 1;
    // One pattern, or as few as the longest one allows; whole bars each.
    for (var i = 0; i < placed.length; made++) {
      final start = bars.barStart(bars.barAt(placed[i].tick));
      var end = start, j = i;
      for (; j < placed.length; j++) {
        final e = bars.barStart(bars.barAt(math.max(placed[j].tick, placed[j].tick + placed[j].length - 1)) + 1);
        if (j > i && math.max(e, end) - start > kMaxPatternSteps * kStepTicks) break;
        end = math.max(end, e);
      }
      final steps = ((end - start) / kStepTicks).ceil().clamp(1, kMaxPatternSteps);
      final notes = <int, List<NoteModel>>{};
      for (; i < j; i++) {
        (notes[placed[i].channel] ??= []).add(_model(placed[i], placed[i].tick - start, steps * kStepTicks));
      }
      while (names.contains('Gravação $number')) {
        number++;
      }
      out.addAll(_fresh(made, steps, notes, at: start, name: 'Gravação ${number++}'));
    }
    return out;
  }

  /// Ticks that played between two clocks of [t], from mark [m] on.
  double _played(NoteTake t, _Mark m, int end) {
    if (m.e.pattern == 0 && _project.tempoMapped) return _project.ticksFrom(m.e.frame, math.max(0, end - m.e.clock));
    var sum = 0.0;
    for (final (i, (at, fpt)) in t._tempo.indexed) {
      final a = math.max(at, m.e.clock);
      final b = i + 1 < t._tempo.length ? math.min(t._tempo[i + 1].$1, end) : end;
      if (b > a) sum += (b - a) / fpt;
    }
    return sum;
  }

  /// Stretches of ticks, in the song or in pattern [of], recorded by [t].
  List<(double, double)> _stretches(NoteTake t, {int? of}) => [
        for (final (i, m) in t._marks.indexed)
          if (m.e.state == MidiEventState.playing && (of == null || m.patternId == of))
            (m.e.tick, m.e.tick + _played(t, m, i + 1 < t._marks.length ? t._marks[i + 1].e.clock : t._endClock ?? _clock)),
      ];

  /// The same inside pattern [p], around its end.
  List<(double, double)> _covered(NoteTake t, PatternModel p) {
    final len = p.length * kStepTicks.toDouble();
    return [
      for (final (x, y) in _stretches(t, of: p.id))
        if (y - x >= len)
          (0, len)
        else ...[
          (x % len, math.min(len, x % len + y - x)),
          if (x % len + y - x > len) (0, x % len + y - x - len),
        ],
    ];
  }

  // ---- played without recording ----

  static const _pause = 4; // seconds

  /// What was played in the last minutes and can be recovered, oldest first: a
  /// pause of [_pause] begins another phrase, and so does a start or stop.
  List<PlayedPhrase> get phrases {
    final out = <List<_Played>>[];
    var end = 0;
    for (final n in _recent) {
      if (_rack.byId(_rack.resolve(n.on.channel)) == null) continue;
      final last = out.lastOrNull?.last;
      if (last == null ||
          n.on.clock - end > _pause * ref.read(projectProvider).sampleRate ||
          last.on.state != n.on.state ||
          last.on.pattern != n.on.pattern) {
        out.add([]);
      }
      out.last.add(n);
      end = math.max(end, n.endClock < 0 ? _clock : n.endClock);
    }
    return [for (final l in out) PlayedPhrase._(l)];
  }

  bool get canRecover => phrases.isNotEmpty;

  /// Puts a phrase (default: the last one) into the current pattern: where it
  /// was heard if that pattern was playing, else from the bar it began in, or
  /// from the pattern's start. What does not fit goes on in new patterns.
  bool recover([PlayedPhrase? phrase]) {
    _inputs.poll();
    final notes = (phrase ?? phrases.lastOrNull)?._notes;
    if (notes == null) return false;
    final p = _pats.model.currentPattern;
    double held(_Played n) => n.endClock < 0 ? _ticks(n.on, _clock - n.on.clock) : n.length;
    final placed = <_Placed>[];
    void put(_Played n, double tick) => placed.add((
          n: n,
          channel: _rack.resolve(n.on.channel),
          tick: math.max(0, tick.round()),
          length: math.max(1, held(n).round()),
        ));
    if (notes.first.playing && notes.every((n) => n.patternId == p.id)) {
      for (final n in notes) {
        put(n, n.on.tick % (p.length * kStepTicks));
      }
    } else {
      final first = notes.first;
      final bars = ref.read(markersProvider.notifier).bars;
      var tick = !first.playing
          ? 0.0
          : first.on.pattern > 0
              ? first.on.tick
              : first.on.tick - bars.barStart(bars.barAt(first.on.tick.floor()));
      put(first, tick);
      for (var i = 1; i < notes.length; i++) {
        final (a, b) = (notes[i - 1], notes[i]);
        tick += b.playing && a.on.pass == b.on.pass
            ? b.on.tick - a.on.tick
            : (b.on.clock - a.on.clock) / a.framesPerTick;
        put(b, tick);
      }
    }
    const most = kMaxPatternSteps * kStepTicks;
    final parts = <int, Map<int, List<NoteModel>>>{};
    final steps = <int, int>{};
    for (final x in placed) {
      final k = x.tick ~/ most, at = x.tick % most;
      ((parts[k] ??= {})[x.channel] ??= []).add(_model(x, at, most));
      steps[k] = math.max(steps[k] ?? 0, at ~/ kStepTicks + 1);
    }
    int bar(int n) => math.min(kMaxPatternSteps, (n / 16).ceil() * 16);
    final here = parts.remove(0) ?? const {}, need = steps[0] ?? 0;
    final rest = parts.keys.toList()..sort();
    final names = [for (final (i, _) in rest.indexed) patternName(_pats.nextId + i)];
    final current = p.id;
    final ok = ref.read(historyProvider.notifier).run(CompoundCommand('Recuperar notas', [
          if (need > p.length) _LengthCommand(_pats, p.id, p.length, bar(need)),
          ..._merge(p, here, const []),
          for (final (i, k) in rest.indexed) ..._fresh(i, bar(steps[k]!), parts[k]!),
        ]));
    if (!ok) return false;
    _recent.removeWhere(notes.contains);
    if (rest.isNotEmpty) {
      _pats.select(current);
      ref.read(hintProvider.notifier).show('Não coube em um pattern: continua em ${names.join(', ')}');
    }
    return true;
  }
}

typedef _Placed = ({_Played n, int channel, int tick, int length});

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

/// A clip of [pattern] at song tick [at], on the first lane with room.
class _AddClipCommand implements EditCommand {
  _AddClipCommand(this.pats, this.pattern, this.at, this.length);
  final Patterns pats;
  final int pattern, at, length;
  int? _lane, _made;

  static int _freeLane(ProjectState s, int from, int to) {
    final tracks = s.tracks;
    for (final (i, t) in tracks.indexed) {
      if (!t.locked && !t.mute && !t.clips.any((c) => s.startTick(c) < to && s.endTick(c) > from)) return i;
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
