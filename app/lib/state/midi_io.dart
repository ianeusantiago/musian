import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../project/midi_file.dart';
import '../project/safe_file.dart';
import 'automation.dart';
import 'autosave.dart';
import 'channel_misc.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'history.dart';
import 'markers.dart';
import 'notes.dart';
import 'patterns.dart';
import 'project_file.dart';
import 'project_state.dart';
import 'save_dialog.dart';
import 'synth.dart';

/// Open dialog for a MIDI file; the path or null.
final midiOpenPickerProvider = Provider<Future<String?> Function()>((ref) => () async {
      final f = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['mid', 'midi'],
        dialogTitle: 'Importar MIDI',
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      return f?.path;
    });

/// Save dialog for the exported `.mid`; the path or null.
final midiSavePickerProvider = Provider<Future<String?> Function(String suggestedName)>((ref) =>
    (name) => ref.read(saveDialogProvider)(title: 'Exportar MIDI', fileName: name, ext: 'mid'));

/// Longest pattern, in steps, and most notes of a channel in it (engine limits).
const _kMaxPatternSteps = 512, _kMaxPatternNotes = 4096;
const _kMaxPatternTicks = _kMaxPatternSteps * kStepTicks;

/// A release this much past a bar line counts as ending on it.
const _kReleaseSlack = kStepTicks ~/ 2;
const _kMaxImportChannels = 128;

/// Most tempo changes imported (the engine takes 65536 points).
const _kMaxTempoChanges = 60000;
const _kMaxImportBytes = 32 << 20;

/// Off the UI isolate: a big or odd file must not freeze the window.
Future<MidiSong> _decode(Uint8List bytes) => Isolate.run(() => decodeMidi(bytes));

/// MIDI import and export (Arquivo menu).
class MidiIo {
  MidiIo(this._ref);
  final Ref _ref;

  void _hint(String m) => _ref.read(hintProvider.notifier).show(m);

  /// While an undo or redo is loading the project is half-way.
  History get _history => _ref.read(historyProvider.notifier);

  // ---- import ----

  /// Asks for a `.mid` and adds its notes as one undo step: a pattern (more
  /// when it is longer than one can be, laid out in the Playlist) and a Musian
  /// Synth per MIDI track and channel. False if cancelled or refused, with
  /// the project unchanged.
  ///
  /// [ready] runs once the file is read: it keeps the safety copy and returns
  /// false to give up.
  /// [file]: already chosen (Browser).
  Future<bool> importFile({Future<bool> Function()? ready, String? file}) async {
    final String? path;
    final MidiSong song;
    try {
      path = file ?? await _ref.read(midiOpenPickerProvider)();
      if (path == null) return false;
      final f = File(path);
      if (await f.length() > _kMaxImportBytes) {
        _hint('Arquivo MIDI grande demais');
        return false;
      }
      song = await _decode(await f.readAsBytes());
    } on MidiFormatException catch (e) {
      _hint(e.message);
      return false;
    } catch (_) {
      _hint('Não foi possível abrir este arquivo');
      return false;
    }
    if (ready == null) {
      await _ref.read(autosaveProvider.notifier).now();
    } else if (!await ready()) {
      return false;
    }
    if (_history.busy && !await _history.settled()) return false;
    if (_ref.read(projectFileProvider).busy) {
      _hint(kProjectBusy);
      return false;
    }
    final name = path.split(RegExp(r'[\\/]')).last;
    return _import(song, name.replaceFirst(RegExp(r'\.midi?$', caseSensitive: false), ''));
  }

  bool _import(MidiSong song, String name) {
    final tracks = song.tracks;
    if (tracks.isEmpty) {
      _hint('Este MIDI não tem notas');
      return false;
    }
    if (tracks.length > _kMaxImportChannels) {
      _hint('Este MIDI tem canais demais (${tracks.length}; o máximo é $_kMaxImportChannels)');
      return false;
    }
    final parts = _split(song);
    final pats = _ref.read(patternsProvider.notifier);
    if (pats.model.patterns.length + parts.length > kMaxPatterns) {
      _hint('Limite de $kMaxPatterns patterns');
      return false;
    }

    final firstId = pats.nextId;
    final patterns = [
      for (final (i, p) in parts.indexed)
        PatternModel(
          id: firstId + i,
          name: parts.length == 1 ? name : '$name (${i + 1})',
          colorIndex: firstId + i - 1,
          length: p.steps,
        ),
    ];
    final data = [for (final _ in tracks) <int, PatternData>{}];
    var divided = 0;
    for (final (ti, t) in tracks.indexed) {
      final notes = [for (final _ in parts) <NoteModel>[]];
      void add(int part, int start, int end, MidiNote n) => notes[part].add(NoteModel(
            id: newNoteId(),
            start: start - parts[part].start,
            length: end - start,
            pitch: n.pitch,
            velocity: n.velocity / 127,
          ));
      var part = 0;
      for (final n in t.notes) {
        while (part + 1 < parts.length && n.start >= parts[part + 1].start) {
          part++;
        }
        // A clip ends its notes: one held past its part goes on in the next.
        var start = n.start;
        final end = n.start + n.length;
        var at = part;
        while (at + 1 < parts.length && end - parts[at + 1].start > _kReleaseSlack) {
          add(at, start, parts[at + 1].start, n);
          start = parts[++at].start;
        }
        if (at > part) divided++;
        add(at, start, at + 1 < parts.length ? math.min(end, parts[at + 1].start) : end, n);
      }
      for (final (i, l) in notes.indexed) {
        if (l.isEmpty) continue;
        if (l.length > _kMaxPatternNotes) {
          _hint('Este MIDI tem notas demais (o máximo é $_kMaxPatternNotes por canal em cada pattern)');
          return false;
        }
        data[ti][patterns[i].id] = PatternData(
            steps: List.unmodifiable(List.filled(patterns[i].length, false)), notes: sortedNotes(l));
      }
    }

    // Tempo and signature only define a project that has nothing yet.
    final empty = _projectEmpty;
    final tempo = _tempoAtFirstNote(song);
    final changes = _tempoChanges(song, parts.last.start + parts.last.steps * kStepTicks);
    final mapped = empty && changes.length > 1 && changes.length <= _kMaxTempoChanges;
    final placed = parts.length > 1 || mapped; // a tempo clip only acts on the Playlist
    final sigs = [
      for (final g in song.signatures)
        if ((placed || g.tick == 0) && g.num <= 32 && g.den <= 32) g,
    ];
    final cmd = _ImportMidiCommand(
      _ref,
      patterns: patterns,
      starts: [for (final p in parts) p.start],
      names: _channelNames(tracks),
      data: data,
      lane: placed ? _freeLane : null,
      bpm: empty ? tempo : null,
      tempo: mapped ? changes : const [],
      signatures: empty && sigs.any((g) => g.num != 4 || g.den != 4)
          ? [
              for (final (i, g) in sigs.indexed)
                Marker(id: i + 1, tick: g.tick, name: '', type: MarkerType.timeSig, num: g.num, den: g.den),
            ]
          : const [],
    );
    if (!_ref.read(historyProvider.notifier).run(cmd)) {
      _hint('Não foi possível importar este MIDI');
      return false;
    }
    final n = tracks.length;
    final cut = switch (divided) {
      0 => '',
      1 => '; 1 nota dividida entre eles',
      _ => '; $divided notas divididas entre eles',
    };
    final kept = _ref.read(projectProvider).bpm;
    final tempoNote = tempo == null
        ? ''
        : !empty
            ? ((tempo - kept).abs() > 0.01 || changes.length > 1 ? '; andamento do projeto mantido (${_bpm(kept)} BPM)' : '')
            : mapped
                ? '; mudanças de andamento em um clipe de tempo'
                : song.tempos.length > 1
                    ? '; mudanças de andamento não importadas'
                    : '';
    _ref.read(hintProvider.notifier).show(
        'MIDI importado: $n ${n == 1 ? 'canal' : 'canais'}'
        '${parts.length > 1 ? ' em ${parts.length} patterns na Playlist$cut' : placed ? ' na Playlist' : ''}$tempoNote',
        duration: Duration(seconds: cut.isEmpty && tempoNote.isEmpty ? 4 : 8));
    return true;
  }

  static String _bpm(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2);

  /// Tempo in force at the first note (120 when it only comes later), null
  /// when the file has none.
  static double? _tempoAtFirstNote(MidiSong song) {
    if (song.tempos.isEmpty) return null;
    final first = song.tracks.map((t) => t.notes.first.start).reduce(math.min);
    final t = song.tempos.where((t) => t.tick <= first).lastOrNull;
    return (t?.bpm ?? 120.0).clamp(kTempoMin, kTempoMax).toDouble();
  }

  /// The tempos of [song] up to its [end] as points of a tempo clip from tick
  /// 0, each held until the next; a single one when nothing changes after the
  /// first note.
  static List<AutoPoint> _tempoChanges(MidiSong song, int end) {
    final first = song.tracks.map((t) => t.notes.first.start).reduce(math.min);
    final out = <AutoPoint>[];
    var changes = false;
    for (final t in [if (song.tempos.isEmpty || song.tempos.first.tick > 0) MidiTempo.bpm(0, 120), ...song.tempos]) {
      final v = tempoNorm(t.bpm);
      if (t.tick >= end || (out.isNotEmpty && out.last.v == v)) continue;
      changes = changes || t.tick > first;
      out.add(AutoPoint(t.tick.toDouble(), v, type: CurveType.hold));
    }
    return changes ? [...out, AutoPoint(end.toDouble(), out.last.v)] : out.sublist(0, 1);
  }

  bool get _projectEmpty =>
      _ref.read(channelRackProvider).isEmpty &&
      _ref.read(automationsProvider).isEmpty &&
      _ref.read(markersProvider).isEmpty &&
      _ref.read(patternsProvider).patterns.every((p) => p.isEmpty) &&
      _ref.read(projectProvider).tracks.every((t) => t.clips.isEmpty);

  /// First unlocked lane below every clip.
  int get _freeLane {
    final ts = _ref.read(projectProvider).tracks;
    var lane = ts.lastIndexWhere((t) => t.clips.isNotEmpty) + 1;
    while (lane < ts.length && ts[lane].locked) {
      lane++;
    }
    return lane;
  }

  /// Start tick and length of the patterns that hold [song]: one when it
  /// fits, else cut on the bar line fewest notes cross within reach (the last
  /// such line).
  static List<({int start, int steps})> _split(MidiSong song) {
    final onsets = <int>[], ends = <int>[];
    var end = 1;
    for (final t in song.tracks) {
      for (final n in t.notes) {
        onsets.add(n.start);
        ends.add(math.max(n.start + 1, n.start + n.length - _kReleaseSlack));
        end = math.max(end, ends.last);
      }
    }
    onsets.sort();
    ends.sort();
    final lines = _barLines(song.signatures, end);
    final total = lines.last;

    final parts = <({int start, int steps})>[];
    var from = 0, line = 0, started = 0, ended = 0;
    while (total - from > _kMaxPatternTicks) {
      var cut = from + _kMaxPatternTicks; // no usable bar line: cut anyway
      int? best;
      while (line < lines.length && lines[line] <= from) {
        line++;
      }
      for (var i = line; i < lines.length && lines[i] - from <= _kMaxPatternTicks; i++) {
        final at = lines[i];
        while (started < onsets.length && onsets[started] < at) {
          started++;
        }
        while (ended < ends.length && ends[ended] <= at) {
          ended++;
        }
        final crossing = started - ended;
        if ((at - from) % kStepTicks == 0 && (best == null || crossing <= best)) {
          best = crossing;
          cut = at;
        }
      }
      // The next window starts before the lines just counted.
      while (started > 0 && onsets[started - 1] >= cut) {
        started--;
      }
      while (ended > 0 && ends[ended - 1] > cut) {
        ended--;
      }
      parts.add((start: from, steps: (cut - from) ~/ kStepTicks));
      from = cut;
    }
    return parts..add((start: from, steps: ((total - from) / kStepTicks).ceil()));
  }

  /// Bar lines after tick 0, up to the first at or past [end].
  static List<int> _barLines(List<MidiTimeSig> sigs, int end) {
    final all = [if (sigs.isEmpty || sigs.first.tick > 0) const MidiTimeSig(0, 4, 4), ...sigs];
    final out = <int>[];
    for (final (i, g) in all.indexed) {
      final bar = math.max(1, g.num * kWholeTicks ~/ g.den);
      final next = i + 1 < all.length ? all[i + 1].tick : null;
      for (var at = g.tick + bar;; at += bar) {
        out.add(next != null && at > next ? next : at);
        if (out.last >= end) return out;
        if (next != null && at >= next) break;
      }
    }
    return out;
  }

  static List<String> _channelNames(List<MidiTrack> tracks) => [
        for (final (i, t) in tracks.indexed)
          if (t.name.isEmpty)
            t.channel == 9 ? 'Bateria' : 'MIDI ${i + 1}'
          else if (tracks.where((o) => o.name == t.name).length > 1)
            '${t.name} (canal ${t.channel + 1})'
          else
            t.name,
      ];

  // ---- export ----

  /// Asks for a destination and writes the whole [song] (Playlist) or the
  /// current pattern as a format 1 file. Muted notes, clips and Playlist
  /// tracks are left out, and so are slide notes (they start no sound);
  /// channel mute and solo are ignored.
  Future<bool> export({required bool song}) async {
    if (_history.busy && !await _history.settled()) return false;
    final midi = song ? _songToMidi() : _patternToMidi();
    if (midi.tracks.isEmpty) {
      _hint(song ? 'A Playlist não tem notas para exportar' : 'O pattern não tem notas para exportar');
      return false;
    }
    final project = _ref.read(projectFileProvider).name;
    try {
      final picked = await _ref.read(saveGateProvider).pick(
          () => _ref.read(projectFileProvider.notifier).identity,
          () => _ref.read(midiSavePickerProvider)(song ? '$project.mid' : '$project - ${midi.name}.mid'));
      if (picked == null) return false;
      final path = picked.toLowerCase().endsWith('.midi') ? picked : withExtension(picked, 'mid');
      if (path == null) {
        _hint(fileExistsHint(picked, 'mid'));
        return false;
      }
      await _ref.read(saveGateProvider).track(() async {
        await writeFileAtomically(path, (tmp) => File(tmp).writeAsBytes(encodeMidi(midi), flush: true));
        return true;
      }());
      _hint('MIDI exportado: ${path.split(RegExp(r'[\\/]')).last}');
      return true;
    } catch (_) {
      _hint('Não foi possível exportar o MIDI');
      return false;
    }
  }

  MidiSong _patternToMidi() {
    final p = _ref.read(patternsProvider).currentPattern;
    final sig = _ref.read(markersProvider.notifier).bars.signatureAt(0);
    return MidiSong(
      name: p.name,
      endTick: p.length * kStepTicks,
      tempos: [MidiTempo.bpm(0, _ref.read(projectProvider).bpm)],
      signatures: _sigs([(tick: 0, num: sig.num, den: sig.den)]),
      tracks: _tracks((c) => _hits(c, p)),
    );
  }

  MidiSong _songToMidi() {
    final model = _ref.read(projectProvider);
    final patterns = _ref.read(patternsProvider);
    final clips = [
      for (final t in model.tracks)
        if (!t.mute)
          for (final c in t.clips)
            if (c.isPattern && !c.muted && c.ticks != null) c,
    ];
    final tracks = _tracks((c) {
      final out = <MidiNote>[];
      final hits = <int, List<MidiNote>>{};
      for (final clip in clips) {
        final p = patterns.byId(clip.pattern);
        if (p == null) continue;
        final notes = hits.putIfAbsent(p.id, () => _hits(c, p));
        if (notes.isEmpty) continue;
        // Pattern-local time runs from the clip's offset and loops.
        final t = clip.ticks!;
        final from = t.offset, to = t.offset + t.length, period = p.length * kStepTicks;
        for (var pass = from ~/ period * period; pass < to; pass += period) {
          for (final n in notes) {
            final at = pass + n.start;
            if (at < from || at >= to) continue;
            out.add(MidiNote(
              start: t.start + at - from,
              length: math.min(n.length, to - at),
              pitch: n.pitch,
              velocity: n.velocity,
            ));
          }
        }
      }
      return out;
    });
    final end = clips.fold(0, (e, c) => math.max(e, c.ticks!.start + c.ticks!.length));
    return MidiSong(
      name: _ref.read(projectFileProvider).name,
      endTick: end,
      tempos: _songTempos(model.bpm, end),
      signatures: _sigs(_ref.read(markersProvider.notifier).signatures.where((g) => g.tick < end)),
      tracks: tracks,
    );
  }

  static List<MidiTimeSig> _sigs(Iterable<({int tick, int num, int den})> sigs) => [
        for (final g in sigs)
          if (g.den > 0 && g.den & (g.den - 1) == 0) MidiTimeSig(g.tick, g.num, g.den),
      ];

  /// The tempo automation as MIDI tempo events (ramps in steps of a
  /// sixteenth), or the project tempo.
  List<MidiTempo> _songTempos(double bpm, int end) {
    final map = tempoMapOf(_ref.read(automationsProvider), _ref.read(projectProvider.notifier).allClips, bpm);
    if (map.isEmpty) return [MidiTempo.bpm(0, bpm)];
    final out = <MidiTempo>[];
    void add(double tick, double bpm) {
      final t = MidiTempo.bpm(math.max(0, tick.round()), bpm);
      if (t.tick > end || (out.isNotEmpty && out.last.microsPerQuarter == t.microsPerQuarter)) return;
      out.add(t);
    }

    add(0, map.first.bpm);
    for (final (i, a) in map.indexed) {
      add(a.tick, a.bpm);
      final b = i + 1 < map.length ? map[i + 1] : null;
      if (b == null || a.curve != 0 || a.bpm == b.bpm) continue;
      for (var t = a.tick + kStepTicks; t < b.tick && t <= end; t += kStepTicks) {
        add(t, a.bpm + (b.bpm - a.bpm) * (t - a.tick) / (b.tick - a.tick));
      }
    }
    return out;
  }

  /// One MIDI track per channel with notes. MIDI channels go round 1..16
  /// without 10, which players reserve for drums.
  List<MidiTrack> _tracks(List<MidiNote> Function(ChannelModel) notesOf) {
    final out = <MidiTrack>[];
    for (final c in _ref.read(channelRackProvider)) {
      final notes = notesOf(c);
      if (notes.isEmpty) continue;
      final ch = out.length % 15;
      out.add(MidiTrack(name: c.name, channel: ch < 9 ? ch : ch + 1, notes: notes));
    }
    return out;
  }

  /// What [c] plays in one pass of [p]: steps (pitch, velocity, shift, swing
  /// and repeats applied, as the engine does) and Piano Roll notes.
  List<MidiNote> _hits(ChannelModel c, PatternModel p) {
    final d = p.dataFor(c.id);
    final out = <MidiNote>[];
    void add(double start, double length, int pitch, double velocity) {
      if (velocity <= 0) return;
      out.add(MidiNote(
        start: start.round(),
        length: math.max(1, length.round()),
        pitch: pitch,
        velocity: (velocity * 127).round().clamp(1, 127),
      ));
    }

    final swing = math.max(_ref.read(projectProvider).swing, c.isLayer ? 0.0 : c.misc[MiP.swing]);
    for (var i = 0; i < d.steps.length && i < p.length; i++) {
      if (!d.steps[i]) continue;
      final s = d.propsAt(i);
      final at = (i + s.shift + (i.isOdd ? swing * 0.5 : 0)) * kStepTicks;
      final reps = math.max(1, s.rep);
      for (var k = 0; k < reps; k++) {
        add(at + k * kStepTicks / reps, kStepTicks / reps, s.pitch, s.velocity);
      }
    }
    for (final n in d.notes) {
      if (n.muted || n.slide || n.start >= p.length * kStepTicks) continue;
      add(n.start.toDouble(), n.length.toDouble(), n.pitch, n.velocity);
    }
    return out;
  }
}

final midiIoProvider = Provider<MidiIo>(MidiIo.new);

/// Everything one import adds: patterns, channels and, for an empty project,
/// tempo and signatures; [lane] lays the patterns out in the Playlist.
class _ImportMidiCommand implements EditCommand {
  _ImportMidiCommand(
    Ref ref, {
    required this.patterns,
    required this.starts,
    required this.names,
    required this.data,
    required this.lane,
    required this.bpm,
    required this.tempo,
    required List<Marker> signatures,
  })  : _ref = ref,
        _pats = ref.read(patternsProvider.notifier),
        _rack = ref.read(channelRackProvider.notifier),
        _marks = signatures.isEmpty
            ? null
            : MarkersCommand(ref.read(markersProvider.notifier), const [], signatures, 'Import MIDI');

  final Ref _ref;
  final Patterns _pats;
  final ChannelRack _rack;
  final MarkersCommand? _marks;
  final List<PatternModel> patterns;

  /// Song tick of each pattern.
  final List<int> starts;
  final List<String> names;

  /// Per channel: pattern id -> data.
  final List<Map<int, PatternData>> data;
  final int? lane;
  final double? bpm;

  /// Points of the tempo clip, from tick 0 (empty = none).
  final List<AutoPoint> tempo;
  CreateAutomationClipCommand? _tempo;
  bool _tempoMade = false;

  double _bpmBefore = 0;
  int _patternBefore = 0;
  int? _channelBefore;

  /// Channels as last removed by an undo, in rack order.
  List<(ChannelModel, int, Map<int, PatternData>)>? _removed;
  List<int> _ids = const []; // added channels, first ids
  int _made = 0; // patterns created
  final _clips = <PaintPatternClipCommand>[];
  int _painted = 0;

  @override
  String get label => 'Import MIDI';

  @override
  bool apply(ProjectState s) {
    _bpmBefore = _ref.read(projectProvider).bpm;
    _patternBefore = _pats.currentId;
    _channelBefore = _ref.read(selectedChannelProvider);
    _made = _painted = 0;
    if (!_add(s)) {
      _remove(s);
      _removed = null;
      _ids = const [];
      return false;
    }
    return true;
  }

  bool _add(ProjectState s) {
    if (bpm case final b?) {
      if (!s.setBpm(b)) return false;
    }
    _marks?.apply(s);
    for (final p in patterns) {
      if (!_pats.applyCreate(p)) return false;
      _made++;
    }
    final again = _removed;
    if (again != null) {
      for (final (m, i, d) in again) {
        if (_addChannel(m, i, d, alias: true) == null) return false;
      }
    } else {
      _ids = [];
      for (final (i, name) in names.indexed) {
        final m = ChannelModel(
            id: 0, name: name, path: '', kind: ChannelKind.synth, synthParams: kSynthDefaults);
        final id = _addChannel(m, _ref.read(channelRackProvider).length, data[i], alias: false);
        if (id == null) return false;
        _ids.add(id);
      }
    }
    if (lane case final l?) {
      if (_clips.isEmpty) {
        for (final (i, p) in patterns.indexed) {
          _clips.add(PaintPatternClipCommand(_pats, l, p.id, s.tickFrames(starts[i])));
        }
      }
      for (final c in _clips) {
        if (!c.apply(s)) return false;
        _painted++;
      }
    }
    if (tempo.isNotEmpty) {
      final autos = _ref.read(automationsProvider.notifier);
      final cmd = _tempo ??= CreateAutomationClipCommand(
          autos, const AutoTarget(kAutoTempo), 'Tempo', tempo.first.v,
          at: (start: 0, length: tempo.last.t.round(), offset: 0));
      if (!(_tempoMade = cmd.apply(s))) return false;
      if (!autos.applyPoints(_ref.read(automationsProvider).last.id, tempo)) return false;
    }
    _pats.select(patterns.first.id);
    _ref.read(selectedChannelProvider.notifier).select(_rack.resolve(_ids.first));
    return true;
  }

  /// The new channel's id, or null when the engine refuses. A synth is
  /// restored synchronously, so the rack already has it (or not) on return.
  int? _addChannel(ChannelModel m, int index, Map<int, PatternData> d, {required bool alias}) {
    final before = {for (final c in _ref.read(channelRackProvider)) c.id};
    _rack.restore(m, index, d, alias).ignore();
    for (final c in _ref.read(channelRackProvider)) {
      if (!before.contains(c.id)) return c.id;
    }
    return null;
  }

  @override
  void revert(ProjectState s) => _remove(s);

  /// Takes back whatever [_add] got to.
  void _remove(ProjectState s) {
    if (_tempoMade) _tempo!.revert(s);
    _tempoMade = false;
    for (final c in _clips.take(_painted).toList().reversed) {
      c.revert(s);
    }
    _painted = 0;
    final removed = <(ChannelModel, int, Map<int, PatternData>)>[];
    for (final id in _ids.reversed) {
      if (_rack.applyRemove(_rack.resolve(id)) case final r?) removed.add(r);
    }
    _removed = removed.reversed.toList();
    _pats.select(_patternBefore);
    for (final p in patterns.take(_made).toList().reversed) {
      _pats.applyDelete(p.id);
    }
    _made = 0;
    _marks?.revert(s);
    // A tempo set by hand after the import stays.
    if (bpm != null && _ref.read(projectProvider).bpm == bpm) s.setBpm(_bpmBefore);
    _ref.read(selectedChannelProvider.notifier).select(_channelBefore);
  }
}
