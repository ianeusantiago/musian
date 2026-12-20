/// Pure music theory helpers: scales × 12 roots and chord stamps.
/// Pitch classes: 0 = C … 11 = B. MIDI pitch 0–127.
library;

enum Scale {
  major('Maior', [0, 2, 4, 5, 7, 9, 11]),
  naturalMinor('Menor natural', [0, 2, 3, 5, 7, 8, 10]),
  harmonicMinor('Menor harmônica', [0, 2, 3, 5, 7, 8, 11]),
  melodicMinor('Menor melódica', [0, 2, 3, 5, 7, 9, 11]),
  dorian('Dórico', [0, 2, 3, 5, 7, 9, 10]),
  phrygian('Frígio', [0, 1, 3, 5, 7, 8, 10]),
  lydian('Lídio', [0, 2, 4, 6, 7, 9, 11]),
  mixolydian('Mixolídio', [0, 2, 4, 5, 7, 9, 10]),
  locrian('Lócrio', [0, 1, 3, 5, 6, 8, 10]),
  majorPentatonic('Pentatônica maior', [0, 2, 4, 7, 9]),
  minorPentatonic('Pentatônica menor', [0, 3, 5, 7, 10]),
  blues('Blues', [0, 3, 5, 6, 7, 10]),
  chromatic('Cromática', [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);

  const Scale(this.label, this.intervals);
  final String label;
  final List<int> intervals;
}

const kPitchClassNames = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];

/// True when [pitch] belongs to [scale] rooted at pitch class [root] (0–11).
bool inScale(int pitch, int root, Scale scale) => scale.intervals.contains((pitch - root) % 12);

/// Next in-scale pitch strictly above ([dir] > 0) or below ([dir] < 0) [pitch];
/// null when none within 0–127.
int? nextInScale(int pitch, int dir, int root, Scale scale) {
  final d = dir >= 0 ? 1 : -1;
  for (var p = pitch + d; p >= 0 && p <= 127; p += d) {
    if (inScale(p, root, scale)) return p;
  }
  return null;
}

/// Nearest in-scale pitch to [pitch] (ties go down), clamped to 0–127.
int snapToScale(int pitch, int root, Scale scale) {
  final p = pitch.clamp(0, 127);
  for (var d = 0; d < 12; d++) {
    if (p - d >= 0 && inScale(p - d, root, scale)) return p - d;
    if (p + d <= 127 && inScale(p + d, root, scale)) return p + d;
  }
  return p;
}

enum Chord {
  major('Maior', [0, 4, 7]),
  minor('Menor', [0, 3, 7]),
  dim('Dim', [0, 3, 6]),
  aug('Aum', [0, 4, 8]),
  sus2('Sus2', [0, 2, 7]),
  sus4('Sus4', [0, 5, 7]),
  six('6', [0, 4, 7, 9]),
  m6('m6', [0, 3, 7, 9]),
  seven('7', [0, 4, 7, 10]),
  maj7('Maj7', [0, 4, 7, 11]),
  m7('m7', [0, 3, 7, 10]),
  dim7('Dim7', [0, 3, 6, 9]),
  m7b5('m7b5', [0, 3, 6, 10]),
  nine('9', [0, 4, 7, 10, 14]),
  maj9('Maj9', [0, 4, 7, 11, 14]),
  m9('m9', [0, 3, 7, 10, 14]),
  add9('Add9', [0, 4, 7, 14]),
  eleven('11', [0, 4, 7, 10, 14, 17]),
  thirteen('13', [0, 4, 7, 10, 14, 21]);

  const Chord(this.label, this.intervals);
  final String label;
  final List<int> intervals;
}

/// Intervals of [chord] in [inversion] (0..3, clamped to member count − 1):
/// each inversion moves the lowest member up an octave. Sorted ascending.
List<int> chordIntervals(Chord chord, int inversion) {
  final iv = [...chord.intervals];
  final inv = inversion.clamp(0, iv.length - 1);
  for (var i = 0; i < inv; i++) {
    iv
      ..add(iv.removeAt(0) + 12)
      ..sort();
  }
  return iv;
}

/// Pitches of [chord] on [rootPitch]; members outside 0–127 are dropped.
List<int> chordPitches(int rootPitch, Chord chord, int inversion) => [
      for (final i in chordIntervals(chord, inversion))
        if (rootPitch + i >= 0 && rootPitch + i <= 127) rootPitch + i,
    ];
