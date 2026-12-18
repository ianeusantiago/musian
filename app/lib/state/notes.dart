import 'dart:math' as math;

/// Piano-roll notes: ticks at PPQ 96 (1 step = 24), MIDI pitch 0–127
/// (C5 = 72 = sample unpitched), velocity 0–1.
const kStepTicks = 24;
const kRootPitch = 72;
const kDefaultVelocity = 0.78;
const kMaxPitch = 127;

int _nextNoteId = 1;
int newNoteId() => _nextNoteId++;

class NoteModel {
  const NoteModel({
    required this.id,
    required this.start,
    required this.length,
    required this.pitch,
    this.velocity = kDefaultVelocity,
    this.muted = false,
  });

  final int id;
  final int start;
  final int length;
  final int pitch;
  final double velocity;
  final bool muted;

  int get end => start + length;

  NoteModel copyWith({int? id, int? start, int? length, int? pitch, double? velocity, bool? muted}) =>
      NoteModel(
        id: id ?? this.id,
        start: start ?? this.start,
        length: length ?? this.length,
        pitch: pitch ?? this.pitch,
        velocity: velocity ?? this.velocity,
        muted: muted ?? this.muted,
      );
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
