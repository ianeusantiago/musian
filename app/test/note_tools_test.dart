import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/music_theory.dart';
import 'package:musian/state/note_tools.dart';
import 'package:musian/state/notes.dart';

NoteModel n(int id, int start, int length, int pitch, [double vel = 0.8, bool muted = false]) =>
    NoteModel(id: id, start: start, length: length, pitch: pitch, velocity: vel, muted: muted);

/// (start, length, pitch) triples, sorted.
List<(int, int, int)> slp(List<NoteModel> ns) => [for (final x in sortedNotes(ns)) (x.start, x.length, x.pitch)];

IdAlloc ids([int from = 1000]) {
  var next = from;
  return () => next++;
}

void main() {
  group('targets', () {
    test('empty pattern returns the same list instance (no-op)', () {
      final empty = <NoteModel>[];
      expect(identical(quantize(empty, {}, const QuantizeParams()), empty), isTrue);
      expect(identical(glue(empty, {}), empty), isTrue);
      expect(identical(scaleLevels(empty, {}, const ScaleLevelsParams()), empty), isTrue);
    });

    test('no-effect results return the same instance for all 13 tools', () {
      final ns = [n(1, 0, 24, 60), n(2, 48, 24, 64)];
      final r = [
        quantize(ns, {}, const QuantizeParams()),
        chop(ns, {}, const ChopParams(), newId: ids()),
        glue(ns, {}),
        articulate(ns, {}, const ArticulateParams(mode: ArticulateMode.fraction)),
        strum(ns, {}, const StrumParams()),
        arpeggiate(ns, {}, const ArpParams(), newId: ids()),
        flam([n(1, 0, 24, 60)], {}, const FlamParams(), newId: ids()),
        claw(ns, {}, const ClawParams(everyN: 4)),
        limit(ns, {}, const LimitParams()),
        flip([n(1, 0, 24, 60)], {}, const FlipParams()),
        randomize(ns, {}, const RandomizeParams(density: 0), newId: ids()),
        scaleLevels(ns, {}, const ScaleLevelsParams()),
        lfo(ns, {}, const LfoParams(amount: 0, offset: 0.8)),
      ];
      expect(r.length, 13);
      for (var i = 0; i < r.length; i++) {
        expect(identical(r[i], ns) || i == 6 || i == 9, isTrue, reason: 'tool $i');
      }
      final one = [n(1, 0, 24, 60)];
      expect(identical(flam(one, {}, const FlamParams(), newId: ids()), one), isTrue);
      expect(identical(flip(one, {}, const FlipParams()), one), isTrue);
    });

    test('empty selection applies to all; selection limits', () {
      final ns = [n(1, 5, 24, 60), n(2, 29, 24, 62)];
      expect(slp(quantize(ns, {}, const QuantizeParams())), [(0, 24, 60), (24, 24, 62)]);
      expect(slp(quantize(ns, {2}, const QuantizeParams())), [(5, 24, 60), (24, 24, 62)]);
    });
  });

  group('quantize', () {
    test('full strength start and length; start only; half strength', () {
      final ns = [n(1, 13, 30, 60)];
      expect(slp(quantize(ns, {}, const QuantizeParams())), [(24, 24, 60)]);
      expect(slp(quantize(ns, {}, const QuantizeParams(startOnly: true))), [(24, 30, 60)]);
      expect(slp(quantize(ns, {}, const QuantizeParams(startStrength: 0.5, lengthStrength: 0))),
          [(19, 30, 60)]);
      expect(slp(quantize([n(1, 0, 3, 60)], {}, const QuantizeParams(gridTicks: 96))), [(0, 96, 60)]);
    });
  });

  group('chop', () {
    test('pieces keep pitch/velocity, new ids, remainder piece', () {
      final out = chop([n(1, 0, 60, 60, 0.5, true)], {}, const ChopParams(pieceTicks: 24), newId: ids());
      expect(slp(out), [(0, 24, 60), (24, 24, 60), (48, 12, 60)]);
      expect(out.every((x) => x.velocity == 0.5 && x.muted), isTrue);
      expect({for (final x in out) x.id}, {1, 1000, 1001});
    });
    test('note shorter than piece unchanged', () {
      expect(slp(chop([n(1, 0, 10, 60)], {}, const ChopParams(), newId: ids())), [(0, 10, 60)]);
    });
  });

  group('glue', () {
    test('merges touching/overlapping same pitch only', () {
      final ns = [n(1, 0, 24, 60), n(2, 24, 24, 60), n(3, 40, 24, 60), n(4, 0, 48, 64), n(5, 100, 4, 60)];
      expect(slp(glue(ns, {})), [(0, 48, 64), (0, 64, 60), (100, 4, 60)]);
    });
    test('overlapping chords of different pitches never merge across pitches', () {
      final ns = [n(1, 0, 48, 60), n(2, 0, 48, 64), n(3, 24, 48, 67)];
      expect(slp(glue(ns, {})), slp(ns));
    });
  });

  group('articulate', () {
    final ns = [n(1, 0, 10, 60), n(2, 0, 10, 64), n(3, 48, 10, 62), n(4, 96, 10, 60)];
    test('legato to next start, chords kept per pitch, last unchanged', () {
      expect(slp(articulate(ns, {}, const ArticulateParams())),
          [(0, 48, 64), (0, 48, 60), (48, 48, 62), (96, 10, 60)]);
    });
    test('fraction and staccato', () {
      expect(slp(articulate([n(1, 0, 40, 60)], {}, const ArticulateParams(mode: ArticulateMode.fraction, fraction: 1.5))),
          [(0, 60, 60)]);
      expect(slp(articulate([n(1, 0, 40, 60)], {}, const ArticulateParams(mode: ArticulateMode.staccato))),
          [(0, 10, 60)]);
      expect(slp(articulate([n(1, 0, 1, 60)], {}, const ArticulateParams(mode: ArticulateMode.staccato))),
          [(0, 1, 60)]);
    });
  });

  group('strum', () {
    final chord = [n(1, 0, 48, 60), n(2, 0, 48, 64), n(3, 0, 48, 67)];
    test('up offsets low to high, end kept', () {
      expect(slp(strum(chord, {}, const StrumParams(timeSteps: 0.5))), [(0, 48, 60), (12, 36, 64), (24, 24, 67)]);
    });
    test('down and velocity curve', () {
      final out = strum(chord, {}, const StrumParams(timeSteps: 0.5, direction: StrumDirection.down, velocityCurve: 1));
      expect(slp(out), [(0, 48, 67), (12, 36, 64), (24, 24, 60)]);
      final v = {for (final x in out) x.pitch: x.velocity};
      expect(v[67], closeTo(0.8, 1e-9));
      expect(v[64], closeTo(0.4, 1e-9));
      expect(v[60], kStrumMinVelocity);
    });
    test('alternate flips each chord', () {
      final two = [...chord, n(4, 96, 48, 60), n(5, 96, 48, 64)];
      expect(slp(strum(two, {}, const StrumParams(timeSteps: 1, direction: StrumDirection.alternate))),
          [(0, 48, 60), (24, 24, 64), (47, 1, 67), (96, 48, 64), (120, 24, 60)]);
    });
  });

  group('arpeggiate', () {
    final chord = [n(1, 0, 96, 60), n(2, 0, 96, 64), n(3, 0, 96, 67)];
    test('up at 1/16 over chord length, new ids', () {
      final out = arpeggiate(chord, {}, const ArpParams(), newId: ids());
      expect(slp(out), [(0, 24, 60), (24, 24, 64), (48, 24, 67), (72, 24, 60)]);
      expect(out.every((x) => x.id >= 1000), isTrue);
    });
    test('down, gate, 2 octaves, up-down', () {
      expect(slp(arpeggiate(chord, {}, const ArpParams(pattern: ArpPattern.down, gate: 0.5), newId: ids())),
          [(0, 12, 67), (24, 12, 64), (48, 12, 60), (72, 12, 67)]);
      expect([for (final x in sortedNotes(arpeggiate(chord, {}, const ArpParams(rateTicks: 12, octaves: 2), newId: ids()))) x.pitch],
          [60, 64, 67, 72, 76, 79, 60, 64]);
      expect([for (final x in sortedNotes(arpeggiate(chord, {}, const ArpParams(rateTicks: 12, pattern: ArpPattern.upDown), newId: ids()))) x.pitch],
          [60, 64, 67, 64, 60, 64, 67, 64]);
    });
    test('random deterministic by seed; single notes untouched; never past chord end', () {
      List<int> r(int seed) => [
            for (final x in sortedNotes(arpeggiate(chord, {}, ArpParams(rateTicks: 12, pattern: ArpPattern.random, seed: seed), newId: ids())))
              x.pitch
          ];
      expect(r(7), r(7));
      expect(r(7), [64, 67, 67, 60, 60, 67, 64, 67]);
      expect(r(8), isNot(r(7)));
      expect(slp(arpeggiate([n(1, 0, 96, 60)], {}, const ArpParams(), newId: ids())), [(0, 96, 60)]);
      final odd = arpeggiate([n(1, 0, 30, 60), n(2, 0, 30, 64)], {}, const ArpParams(), newId: ids());
      expect(slp(odd), [(0, 24, 60), (24, 6, 64)]);
    });
  });

  group('flam', () {
    test('adds a quieter copy before each note; clamps at 0', () {
      final out = flam([n(1, 48, 24, 60), n(2, 2, 24, 62)], {}, const FlamParams(offsetTicks: 6, velocityFactor: 0.5), newId: ids());
      expect(slp(out), [(2, 24, 62), (42, 6, 60), (48, 24, 60)]); // flam < 0 skipped
      expect(out.firstWhere((x) => x.start == 42).velocity, closeTo(0.4, 1e-9));
      expect(out.firstWhere((x) => x.start == 42).id, greaterThanOrEqualTo(1000));
    });
  });

  group('claw', () {
    test('removes every 2nd step slice and closes gaps', () {
      final ns = [for (var i = 0; i < 4; i++) n(i + 1, i * 24, 24, 60 + i)];
      expect(slp(claw(ns, {}, const ClawParams(everyN: 2, sliceSteps: 1))), [(0, 24, 60), (24, 24, 62)]);
    });
    test('crossing notes shrink by removed time; fully inside deleted; boundaries', () {
      final ns = [n(1, 0, 96, 60), n(2, 30, 10, 61), n(3, 12, 24, 62), n(4, 24, 24, 63), n(5, 48, 24, 64)];
      expect(slp(claw(ns, {}, const ClawParams())), [(0, 48, 60), (12, 12, 62), (24, 24, 64)]);
    });
  });

  group('limit', () {
    test('folds by octaves into range, optional scale', () {
      final ns = [n(1, 0, 24, 30), n(2, 0, 24, 100), n(3, 0, 24, 61)];
      expect([for (final x in [...limit(ns, {}, const LimitParams(low: 48, high: 72))]..sort((a, b) => a.id - b.id)) x.pitch], [54, 64, 61]);
      expect([for (final x in [...limit(ns, {}, const LimitParams(low: 48, high: 72, inScale: true))]..sort((a, b) => a.id - b.id)) x.pitch],
          [53, 64, 60]);
    });
  });

  test('limit in scale with range narrower than an octave stays in range', () {
    final ns = [n(1, 0, 24, 49), n(2, 0, 24, 40), n(3, 0, 24, 90)];
    final out = [...limit(ns, {}, const LimitParams(low: 61, high: 63, inScale: true))]..sort((a, b) => a.id - b.id);
    expect([for (final x in out) x.pitch], [62, 62, 62]);
  });

  test('chop presets', () {
    expect(ChopParams.presets, {'1/2': 192, '1/4': 96, '1/8': 48, '1/16': 24, '1/8 T': 32, '1/16 T': 16});
    expect(slp(chop([n(1, 0, 48, 60)], {}, ChopParams(pieceTicks: ChopParams.presets['1/16 T']!), newId: ids())),
        [(0, 16, 60), (16, 16, 60), (32, 16, 60)]);
  });

  group('flip', () {
    final ns = [n(1, 0, 24, 60), n(2, 48, 48, 67)];
    test('horizontal mirrors time in span', () {
      expect(slp(flip(ns, {}, const FlipParams())), [(0, 48, 67), (72, 24, 60)]);
    });
    test('vertical around center or pivot, clamped', () {
      expect(slp(flip(ns, {}, const FlipParams(axis: FlipAxis.vertical))), [(0, 24, 67), (48, 48, 60)]);
      expect(slp(flip(ns, {}, const FlipParams(axis: FlipAxis.vertical, pivot: 120))), [(0, 24, 127), (48, 48, 127)]);
    });
  });

  group('randomize', () {
    test('generate is deterministic, in span, in range and scale', () {
      const p = RandomizeParams(seed: 3, density: 1, lowPitch: 60, highPitch: 72, scaleOnly: true, root: 0, scale: Scale.major);
      final a = randomize([], {}, p, newId: ids());
      final b = randomize([], {}, p, newId: ids());
      expect(slp(a), slp(b));
      expect(a.length, 16);
      for (final x in a) {
        expect(x.start, inInclusiveRange(0, 383));
        expect(x.pitch, inInclusiveRange(60, 72));
        expect(inScale(x.pitch, 0, Scale.major), isTrue);
        expect(x.length, 24);
        expect(x.velocity, inInclusiveRange(0.5, 1.0));
      }
      expect(randomize([], {}, const RandomizeParams(density: 0), newId: ids()), isEmpty);
    });
    test('generate keeps existing notes and uses their span', () {
      final ns = [n(1, 96, 96, 60)];
      final out = randomize(ns, {}, const RandomizeParams(density: 1), newId: ids());
      expect(out.length, 1 + 4);
      expect(out.where((x) => x.id != 1).every((x) => x.start >= 96 && x.start < 192), isTrue);
    });
    test('vary velocity/start deterministic and clamped', () {
      final ns = [n(1, 0, 24, 60, 0.99), n(2, 48, 24, 62, 0.01)];
      const p = RandomizeParams(mode: RandomizeMode.vary, seed: 9, velocityVariation: 0.5, startVariationTicks: 10);
      final a = randomize(ns, {}, p, newId: ids());
      expect(slp(a), slp(randomize(ns, {}, p, newId: ids())));
      for (final x in a) {
        expect(x.velocity, inInclusiveRange(0, 1));
        expect(x.start, greaterThanOrEqualTo(0));
        expect(x.pitch, ns.firstWhere((o) => o.id == x.id).pitch);
      }
    });
  });

  group('scale levels', () {
    test('factor, center, offset, clamp', () {
      final ns = [n(1, 0, 24, 60, 0.8), n(2, 24, 24, 60, 0.2)];
      List<double> v(ScaleLevelsParams p) => [for (final x in scaleLevels(ns, {}, p)) x.velocity];
      expect(v(const ScaleLevelsParams(factor: 0.5)), [closeTo(0.65, 1e-9), closeTo(0.35, 1e-9)]);
      expect(v(const ScaleLevelsParams(factor: 2)), [closeTo(1.0, 1e-9), closeTo(0.0, 1e-9)]);
      expect(v(const ScaleLevelsParams(offset: 0.1)), [closeTo(0.9, 1e-9), closeTo(0.3, 1e-9)]);
    });
  });

  group('lfo', () {
    test('waveforms across selection', () {
      final ns = [for (var i = 0; i < 4; i++) n(i + 1, i * 24, 24, 60)];
      List<double> v(LfoWave w) =>
          [for (final x in sortedNotes(lfo(ns, {}, LfoParams(wave: w, periodSteps: 4, amount: 0.5, offset: 0.5)))) x.velocity];
      expect(v(LfoWave.sine), [closeTo(0.5, 1e-9), closeTo(1, 1e-9), closeTo(0.5, 1e-9), closeTo(0, 1e-9)]);
      expect(v(LfoWave.square), [1, 1, 0, 0]);
      expect(v(LfoWave.saw), [closeTo(0, 1e-9), closeTo(0.25, 1e-9), closeTo(0.5, 1e-9), closeTo(0.75, 1e-9)]);
      expect(v(LfoWave.triangle), [closeTo(0, 1e-9), closeTo(0.5, 1e-9), closeTo(1, 1e-9), closeTo(0.5, 1e-9)]);
    });
  });

  group('global clamps', () {
    test('results keep length>=1, pitch 0..127, start>=0, muted', () {
      final ns = [n(1, 0, 1, 127, 1, true), n(2, 1, 1, 0, 0, true)];
      for (final out in [
        quantize(ns, {}, const QuantizeParams(gridTicks: 96)),
        articulate(ns, {}, const ArticulateParams(mode: ArticulateMode.fraction, fraction: 0.1)),
        flip(ns, {}, const FlipParams(axis: FlipAxis.vertical, pivot: 0)),
        flam(ns, {}, const FlamParams(offsetTicks: 48), newId: ids()),
        strum(ns, {}, const StrumParams(timeSteps: 1)),
      ]) {
        for (final x in out) {
          expect(x.length, greaterThanOrEqualTo(1));
          expect(x.start, greaterThanOrEqualTo(0));
          expect(x.pitch, inInclusiveRange(0, 127));
          expect(x.velocity, inInclusiveRange(0, 1));
          expect(x.muted, isTrue);
        }
      }
    });
  });
}
