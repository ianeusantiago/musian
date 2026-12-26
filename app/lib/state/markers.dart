import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../project/document.dart';
import 'history.dart';
import 'project_state.dart';

/// Playlist marker kinds (FL §9.3): a section name, a time signature change,
/// or one end of the loop region.
enum MarkerType {
  section('Seção'),
  timeSig('Fórmula de compasso'),
  loopStart('Início do loop'),
  loopEnd('Fim do loop');

  const MarkerType(this.label);
  final String label;
}

/// Ticks (PPQ 96) of one whole note.
const kWholeTicks = 384;

class Marker {
  const Marker({
    required this.id,
    required this.tick,
    required this.name,
    this.type = MarkerType.section,
    this.num = 4,
    this.den = 4,
  });
  final int id, tick;
  final String name;
  final MarkerType type;

  /// Time signature of a [MarkerType.timeSig] marker.
  final int num, den;

  Marker copyWith({int? tick, String? name, MarkerType? type, int? num, int? den}) => Marker(
        id: id,
        tick: tick ?? this.tick,
        name: name ?? this.name,
        type: type ?? this.type,
        num: num ?? this.num,
        den: den ?? this.den,
      );

  /// Label drawn on the ruler.
  String get label => type == MarkerType.timeSig ? '$num/$den $name' : name;

  @override
  bool operator ==(Object other) =>
      other is Marker &&
      other.id == id &&
      other.tick == tick &&
      other.name == name &&
      other.type == type &&
      other.num == num &&
      other.den == den;

  @override
  int get hashCode => Object.hash(id, tick, name, type, num, den);
}

/// Bars under time signature changes (same rules as the engine's TimeSigMap):
/// an implicit 4/4 from tick 0, each change restarts bar counting at its
/// tick, a partial bar before a change counts as one bar.
class BarMap {
  BarMap(List<TimeSig> sigs) {
    if (sigs.isEmpty || sigs.first.tick > 0) _segs.add((tick: 0, num: 4, den: 4, bar: 0));
    for (final g in sigs) {
      if (_segs.isNotEmpty && _segs.last.tick == g.tick) _segs.removeLast();
      final bar = _segs.isEmpty ? 0 : _barIn(_segs.last, g.tick, ceil: true);
      _segs.add((tick: g.tick, num: g.num, den: g.den, bar: bar));
    }
  }

  static final fourFour = BarMap(const []);

  final _segs = <({int tick, int num, int den, int bar})>[];

  static int _barTicks(({int tick, int num, int den, int bar}) s) => s.num * kWholeTicks ~/ s.den;

  static int _barIn(({int tick, int num, int den, int bar}) s, int tick, {bool ceil = false}) {
    final d = tick - s.tick, b = _barTicks(s);
    return s.bar + (ceil ? (d + b - 1) ~/ b : d ~/ b);
  }

  ({int tick, int num, int den, int bar}) _segAt(int tick) {
    var s = _segs.first;
    for (final x in _segs) {
      if (x.tick <= tick) s = x;
    }
    return s;
  }

  /// 0-based bar containing [tick].
  int barAt(int tick) => _barIn(_segAt(tick < 0 ? 0 : tick), tick < 0 ? 0 : tick);

  /// First tick of 0-based [bar].
  int barStart(int bar) {
    var s = _segs.first;
    for (final x in _segs) {
      if (x.bar <= bar) s = x;
    }
    final t = s.tick + (bar - s.bar) * _barTicks(s);
    // A partial bar before the next change ends at that change.
    final i = _segs.indexOf(s);
    if (i + 1 < _segs.length && t > _segs[i + 1].tick) return _segs[i + 1].tick;
    return t;
  }

  /// Ticks of one beat (one 1/den note) at [tick].
  int beatTicksAt(int tick) => kWholeTicks ~/ _segAt(tick).den;

  ({int num, int den}) signatureAt(int tick) {
    final s = _segAt(tick);
    return (num: s.num, den: s.den);
  }

  /// Nearest grid line to [tick]: bars, or beats divided by [div] counted
  /// from the bar start (as drawn; the next bar always is a line).
  double nearest(double tick, {int? div}) => _line(tick, div, (x) => x.round());

  /// Grid line at or before [tick].
  double floor(double tick, {int? div}) => _line(tick, div, (x) => x.floor());

  double _line(double tick, int? div, int Function(double) pick) {
    if (tick < 0) return 0;
    final b = barAt(tick.floor());
    final a = barStart(b), n = barStart(b + 1);
    final unit = div == null ? n - a : beatTicksAt(a) / div;
    final t = a + pick((tick - a) / unit) * unit;
    return t > n ? n.toDouble() : t.toDouble();
  }
}

const _kStartSig = 'Compasso';

/// Markers of the arrangement (`.musian`), sorted by tick.
class Markers extends Notifier<List<Marker>> {
  EngineApi get _engine => ref.read(engineProvider);
  History get _history => ref.read(historyProvider.notifier);
  ProjectState get _project => ref.read(projectProvider.notifier);
  int _nextId = 1;
  BarMap _bars = BarMap.fourFour;
  List<TimeSig> _sent = const [];

  @override
  List<Marker> build() {
    _nextId = 1;
    _bars = BarMap.fourFour;
    _sent = const [];
    return const [];
  }

  BarMap get bars => _bars;

  List<Marker> get all => state;

  Marker? byId(int id) => state.where((m) => m.id == id).firstOrNull;

  List<TimeSig> get signatures => [
        for (final m in state)
          if (m.type == MarkerType.timeSig) (tick: m.tick, num: m.num, den: m.den),
      ];

  /// Replaces every marker (no history) and republishes signatures and, with
  /// [loop], the loop when the loop-marker pair changed.
  void applyAll(List<Marker> list, {bool loop = true}) {
    final l = [...list]..sort((a, b) => a.tick != b.tick ? a.tick.compareTo(b.tick) : a.id.compareTo(b.id));
    for (final m in l) {
      if (m.id >= _nextId) _nextId = m.id + 1;
    }
    final pairBefore = loopPair;
    state = List.unmodifiable(l);
    final sigs = signatures;
    if (!_sameSigs(sigs, _sent)) {
      if (_engine.setTimeSignatures(sigs)) _sent = sigs;
      _bars = BarMap(sigs);
    }
    final pair = loopPair;
    if (loop && pair != pairBefore) {
      _project.applyLoop(pair == null ? null : (start: pair.start.toDouble(), end: pair.end.toDouble()));
    }
  }

  /// Ticks of the loop-marker pair, if there is one.
  ({int start, int end})? get loopPair {
    final s = state.where((m) => m.type == MarkerType.loopStart).firstOrNull;
    final e = state.where((m) => m.type == MarkerType.loopEnd).firstOrNull;
    if (s == null || e == null || e.tick <= s.tick) return null;
    return (start: s.tick, end: e.tick);
  }

  static bool _sameSigs(List<TimeSig> a, List<TimeSig> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _run(List<Marker> to, String label) {
    final from = state;
    if (_same(from, to)) return false;
    return _history.run(MarkersCommand(this, from, to, label));
  }

  static bool _same(List<Marker> a, List<Marker> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ---- undoable edits ----

  /// Adds a marker at [tick]; its id, or null.
  int? add(int tick, {MarkerType type = MarkerType.section, String? name, int num = 4, int den = 4}) {
    if (tick < 0) return null;
    final id = _nextId;
    final m = Marker(
        id: id, tick: tick, name: name ?? 'Marcador ${state.length + 1}', type: type, num: num, den: den);
    return _run([...state, m], 'Add marker') ? id : null;
  }

  /// Alt+T: a marker at the playhead.
  int? addAtPlayhead() => add(_project.ticksOf(ref.read(projectProvider).positionFrames));

  bool rename(int id, String name) {
    final m = byId(id);
    final n = name.trim();
    if (m == null || n.isEmpty) return false;
    return _run([for (final x in state) x.id == id ? x.copyWith(name: n) : x], 'Rename marker');
  }

  bool setType(int id, MarkerType type, {int? num, int? den}) {
    final m = byId(id);
    if (m == null) return false;
    if (den != null && !const [1, 2, 4, 8, 16, 32].contains(den)) return false;
    if (num != null && (num < 1 || num > 32)) return false;
    return _run([
      for (final x in state) x.id == id ? x.copyWith(type: type, num: num, den: den) : x,
    ], 'Marker type');
  }

  Marker? get _startSig => state.where((m) => m.type == MarkerType.timeSig && m.tick == 0).lastOrNull;

  /// Time signature the song begins with.
  (int, int) get startSignature => _startSig == null ? (4, 4) : (_startSig!.num, _startSig!.den);

  /// Sets it, with a marker at the start (gone again with 4/4, if made here).
  bool setStartSignature(int num, int den) {
    if ((num, den) == startSignature) return false;
    if (num < 1 || num > 32 || !const [1, 2, 4, 8, 16, 32].contains(den)) return false;
    final m = _startSig;
    if (m == null) return add(0, type: MarkerType.timeSig, name: _kStartSig, num: num, den: den) != null;
    if (num == 4 && den == 4 && m.name == _kStartSig) return delete(m.id);
    return setType(m.id, MarkerType.timeSig, num: num, den: den);
  }

  bool delete(int id) => _run([for (final x in state) if (x.id != id) x], 'Delete marker');

  /// Moves the playhead to marker [id].
  void jump(int id) {
    final m = byId(id);
    if (m != null) _project.seek(_project.tickFrames(m.tick));
  }

  // ---- project ----

  void reset() {
    applyAll(const []);
    _nextId = 1;
  }

  void loadFrom(ProjectDocument doc) {
    applyAll([
      for (final d in doc.markers)
        Marker(
          id: d.id,
          tick: d.tick,
          name: d.name,
          type: MarkerType.values[d.type.clamp(0, MarkerType.values.length - 1)],
          num: d.num,
          den: d.den,
        ),
    ]);
  }
}

final markersProvider = NotifierProvider<Markers, List<Marker>>(Markers.new);

/// Replaces the marker list (one undo step). With [loop], a changed
/// loop-marker pair sets the loop, and undo brings back the one before it.
class MarkersCommand implements EditCommand {
  MarkersCommand(this.markers, this.from, this.to, this.label, {this.loop = true});
  final Markers markers;
  final List<Marker> from, to;
  @override
  final String label;
  final bool loop;
  LoopCommand? _loop;

  @override
  bool apply(ProjectState s) {
    final again = _loop;
    final before = s.loopTicks;
    markers.applyAll(to, loop: loop && again == null);
    if (loop) (_loop ??= LoopCommand(before, s.loopTicks)).apply(s);
    return true;
  }

  @override
  void revert(ProjectState s) {
    markers.applyAll(from, loop: false);
    _loop?.revert(s);
  }
}

/// The loop region's part of an edit. Once the user sets or clears the loop
/// by hand, undo and redo leave it alone.
class LoopCommand implements EditCommand {
  LoopCommand(this.from, this.to);
  final LoopTicks? from, to;
  int? _revision;

  void _set(ProjectState s, LoopTicks? l) {
    _revision ??= s.loopRevision;
    if (_revision == s.loopRevision && s.loopTicks != l) s.applyLoop(l);
  }

  @override
  bool apply(ProjectState s) {
    _set(s, to);
    return true;
  }

  @override
  void revert(ProjectState s) => _set(s, from);

  @override
  String get label => 'Loop';
}
