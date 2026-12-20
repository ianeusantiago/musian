import 'dart:math' as math;

/// Piano-roll notes: ticks at PPQ 96 (1 step = 24), MIDI pitch 0–127
/// (C5 = 72 = sample unpitched), velocity 0–1.
const kStepTicks = 24;
const kRootPitch = 72;
const kDefaultVelocity = 0.78;
const kMaxPitch = 127;

int _nextNoteId = 1;
int newNoteId() => _nextNoteId++;

/// Per-note property defaults (plan 20): pan/modX/modY/fine −1..1, release
/// 0..1 (0.5 = channel default), color group 0..15.
const kDefaultRelease = 0.5;
const kNoteColors = 16;

class NoteModel {
  const NoteModel({
    required this.id,
    required this.start,
    required this.length,
    required this.pitch,
    this.velocity = kDefaultVelocity,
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

  final int id;
  final int start;
  final int length;
  final int pitch;
  final double velocity;
  final bool muted;

  /// −1..1 (added to the channel pan).
  final double pan;

  /// 0..1 → release time ×0.25..×4 (0.5 = ×1).
  final double release;
  final double modX, modY;

  /// −1..1 = ±100 cents.
  final double fine;

  /// Slide notes glide the pitch of sounding notes (same color) and start no voice.
  final bool slide;

  /// Porta notes glide from the previous note's pitch.
  final bool porta;

  /// Color group 0..15 (slides only affect notes of the same group).
  final int color;

  int get end => start + length;

  NoteModel copyWith({
    int? id,
    int? start,
    int? length,
    int? pitch,
    double? velocity,
    bool? muted,
    double? pan,
    double? release,
    double? modX,
    double? modY,
    double? fine,
    bool? slide,
    bool? porta,
    int? color,
  }) =>
      NoteModel(
        id: id ?? this.id,
        start: start ?? this.start,
        length: length ?? this.length,
        pitch: pitch ?? this.pitch,
        velocity: velocity ?? this.velocity,
        muted: muted ?? this.muted,
        pan: pan ?? this.pan,
        release: release ?? this.release,
        modX: modX ?? this.modX,
        modY: modY ?? this.modY,
        fine: fine ?? this.fine,
        slide: slide ?? this.slide,
        porta: porta ?? this.porta,
        color: color ?? this.color,
      );

  /// Same content (id included).
  bool sameAs(NoteModel o) =>
      id == o.id &&
      start == o.start &&
      length == o.length &&
      pitch == o.pitch &&
      velocity == o.velocity &&
      muted == o.muted &&
      pan == o.pan &&
      release == o.release &&
      modX == o.modX &&
      modY == o.modY &&
      fine == o.fine &&
      slide == o.slide &&
      porta == o.porta &&
      color == o.color;
}

/// Properties edited in the Piano Roll's bottom lane.
enum NoteProp {
  velocity('Velocity', 0, 1, kDefaultVelocity),
  pan('Pan', -1, 1, 0),
  fine('Fine pitch', -1, 1, 0),
  release('Release', 0, 1, kDefaultRelease),
  modX('Mod X', -1, 1, 0),
  modY('Mod Y', -1, 1, 0);

  const NoteProp(this.label, this.min, this.max, this.defaultValue);
  final String label;
  final double min, max, defaultValue;

  /// True when the lane bar grows from the middle (bipolar).
  bool get bipolar => min < 0;

  double get(NoteModel n) => switch (this) {
        velocity => n.velocity,
        pan => n.pan,
        fine => n.fine,
        release => n.release,
        modX => n.modX,
        modY => n.modY,
      };

  NoteModel set(NoteModel n, double v) {
    final x = v.clamp(min, max).toDouble();
    return switch (this) {
      velocity => n.copyWith(velocity: x),
      pan => n.copyWith(pan: x),
      fine => n.copyWith(fine: x),
      release => n.copyWith(release: x),
      modX => n.copyWith(modX: x),
      modY => n.copyWith(modY: x),
    };
  }
}

/// FL-style name: C5 = 72.
String noteName(int pitch) {
  const names = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
  return '${names[pitch % 12]}${pitch ~/ 12 - 1}';
}

bool isBlackKey(int pitch) => const [1, 3, 6, 8, 10].contains(pitch % 12);

/// Sorted by start, then pitch (stable order for the engine and tests).
List<NoteModel> sortedNotes(Iterable<NoteModel> notes) =>
    List.unmodifiable([...notes]..sort((a, b) {
        final c = a.start.compareTo(b.start);
        return c != 0 ? c : b.pitch.compareTo(a.pitch);
      }));

/// Transposes the notes in [ids] by [semis]; null when any would leave 0–127.
List<NoteModel>? transposeNotes(List<NoteModel> notes, Set<int> ids, int semis) {
  for (final n in notes) {
    if (ids.contains(n.id) && (n.pitch + semis < 0 || n.pitch + semis > kMaxPitch)) return null;
  }
  return [for (final n in notes) ids.contains(n.id) ? n.copyWith(pitch: n.pitch + semis) : n];
}

/// Copies the notes in [ids] to right after their end; returns the list and the new ids.
(List<NoteModel>, Set<int>) duplicateNotes(List<NoteModel> notes, Set<int> ids) {
  final sel = [for (final n in notes) if (ids.contains(n.id)) n];
  if (sel.isEmpty) return (notes, const {});
  final start = sel.map((n) => n.start).reduce(math.min);
  final end = sel.map((n) => n.end).reduce(math.max);
  final copies = [for (final n in sel) n.copyWith(id: newNoteId(), start: n.start + end - start)];
  return ([...notes, ...copies], {for (final n in copies) n.id});
}

/// Splits note [id] at [tick] (strictly inside it); null if outside.
List<NoteModel>? sliceNote(List<NoteModel> notes, int id, int tick) {
  final i = notes.indexWhere((n) => n.id == id);
  if (i < 0) return null;
  final n = notes[i];
  if (tick <= n.start || tick >= n.end) return null;
  return [
    for (final x in notes)
      if (x.id == id) ...[
        x.copyWith(length: tick - x.start),
        x.copyWith(id: newNoteId(), start: tick, length: x.end - tick),
      ] else
        x,
  ];
}
