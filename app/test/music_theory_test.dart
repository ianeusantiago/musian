import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/music_theory.dart';

void main() {
  group('scales', () {
    test('C major membership', () {
      final ins = [for (var p = 60; p < 72; p++) if (inScale(p, 0, Scale.major)) p];
      expect(ins, [60, 62, 64, 65, 67, 69, 71]);
    });

    test('every scale x root: membership matches intervals and next steps stay in scale', () {
      for (final s in Scale.values) {
        for (var root = 0; root < 12; root++) {
          final count = [for (var p = 0; p < 12; p++) if (inScale(p, root, s)) p].length;
          expect(count, s.intervals.length, reason: '${s.name} root $root');
          expect(inScale(root, root, s), isTrue);
          expect(inScale(root + 48, root, s), isTrue);
          for (var p = 0; p < 127; p++) {
            final up = nextInScale(p, 1, root, s);
            if (up != null) {
              expect(up, greaterThan(p));
              expect(inScale(up, root, s), isTrue);
              for (var q = p + 1; q < up; q++) {
                expect(inScale(q, root, s), isFalse);
              }
            }
            final dn = nextInScale(p + 1, -1, root, s);
            if (dn != null) {
              expect(dn, lessThan(p + 1));
              expect(inScale(dn, root, s), isTrue);
            }
            expect(inScale(snapToScale(p, root, s), root, s), isTrue);
          }
        }
      }
    });

    test('next in scale examples and bounds', () {
      expect(nextInScale(64, 1, 0, Scale.major), 65);
      expect(nextInScale(65, -1, 0, Scale.major), 64);
      expect(nextInScale(60, 1, 0, Scale.minorPentatonic), 63);
      expect(nextInScale(61, 1, 2, Scale.dorian), 62); // D dorian
      expect(nextInScale(127, 1, 0, Scale.chromatic), isNull);
      expect(nextInScale(0, -1, 0, Scale.chromatic), isNull);
      expect(snapToScale(61, 0, Scale.major), 60); // tie goes down
      expect(snapToScale(66, 0, Scale.major), 65);
      expect(snapToScale(130, 0, Scale.major), 127);
    });
  });

  group('chords', () {
    test('intervals', () {
      expect(Chord.major.intervals, [0, 4, 7]);
      expect(Chord.m7b5.intervals, [0, 3, 6, 10]);
      expect(Chord.thirteen.intervals, [0, 4, 7, 10, 14, 21]);
      expect(Chord.values.length, 19);
    });

    test('inversions', () {
      expect(chordIntervals(Chord.major, 0), [0, 4, 7]);
      expect(chordIntervals(Chord.major, 1), [4, 7, 12]);
      expect(chordIntervals(Chord.major, 2), [7, 12, 16]);
      expect(chordIntervals(Chord.major, 3), [7, 12, 16]); // clamped to 2
      expect(chordIntervals(Chord.maj7, 3), [11, 12, 16, 19]);
      for (final c in Chord.values) {
        for (var i = 0; i <= 3; i++) {
          final iv = chordIntervals(c, i);
          expect(iv.length, c.intervals.length);
          for (var k = 1; k < iv.length; k++) {
            expect(iv[k], greaterThan(iv[k - 1]), reason: '${c.name} inv $i');
          }
        }
      }
    });

    test('pitches drop out-of-range members', () {
      expect(chordPitches(60, Chord.minor, 0), [60, 63, 67]);
      expect(chordPitches(122, Chord.major, 0), [122, 126]);
    });
  });
}
