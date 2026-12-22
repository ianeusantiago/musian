import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/midi_file.dart';

/// `4D 54` style hex to bytes.
Uint8List _hex(String s) => Uint8List.fromList(
    [for (final h in s.trim().split(RegExp(r'\s+'))) int.parse(h, radix: 16)]);

List<int> _chunk(String tag, List<int> body, {int? length}) {
  final n = length ?? body.length;
  return [...tag.codeUnits, n >> 24 & 255, n >> 16 & 255, n >> 8 & 255, n & 255, ...body];
}

Uint8List _file(List<List<int>> tracks, {int format = 1, int ppq = 96, int? count}) {
  final n = count ?? tracks.length;
  return Uint8List.fromList([
    ..._chunk('MThd', [0, format, n >> 8, n & 255, ppq >> 8 & 255, ppq & 255]),
    for (final t in tracks) ..._chunk('MTrk', t),
  ]);
}

const _eot = [0, 0xFF, 0x2F, 0];

List<(int, int, int, int)> _notes(MidiTrack t) =>
    [for (final n in t.notes) (n.start, n.length, n.pitch, n.velocity)];

Matcher _malformed([String? part]) => throwsA(isA<MidiFormatException>()
    .having((e) => e.message, 'message', part == null ? isNotEmpty : contains(part)));

void main() {
  group('encode', () {
    test('a small song, byte for byte', () {
      final bytes = encodeMidi(const MidiSong(
        name: 'S',
        endTick: 384,
        tempos: [MidiTempo(0, 500000)],
        signatures: [MidiTimeSig(0, 4, 4)],
        tracks: [
          MidiTrack(name: 'A', channel: 0, notes: [
            MidiNote(start: 0, length: 96, pitch: 60, velocity: 100),
            MidiNote(start: 96, length: 48, pitch: 60, velocity: 127),
          ]),
        ],
      ));
      expect(bytes, _hex('''
        4D 54 68 64 00 00 00 06 00 01 00 02 00 60
        4D 54 72 6B 00 00 00 19
          00 FF 03 01 53
          00 FF 58 04 04 02 18 08
          00 FF 51 03 07 A1 20
          83 00 FF 2F 00
        4D 54 72 6B 00 00 00 1A
          00 FF 03 01 41
          00 90 3C 64
          60 80 3C 00
          00 90 3C 7F
          30 80 3C 00
          81 70 FF 2F 00'''));
    });

    test('names are UTF-8; the channel is in the status byte', () {
      final bytes = encodeMidi(const MidiSong(tracks: [
        MidiTrack(name: 'Violão', channel: 9, notes: [MidiNote(start: 0, length: 1, pitch: 36, velocity: 1)]),
      ]));
      final back = decodeMidi(bytes);
      expect(back.tracks.single.name, 'Violão');
      expect(back.tracks.single.channel, 9);
    });
  });

  group('decode', () {
    test('format 0 with running status, velocity 0 = off, split by channel', () {
      final s = decodeMidi(_file(format: 0, ppq: 96, [
        [
          0, 0xFF, 0x03, 4, ...'Song'.codeUnits,
          0, 0xFF, 0x51, 3, 0x06, 0x1A, 0x80, // 400000 us = 150 BPM
          0, 0xFF, 0x58, 4, 3, 2, 24, 8, // 3/4
          0, 0x90, 60, 100,
          0, 64, 90, // running status
          48, 60, 0, // off by velocity 0
          0, 64, 0,
          0, 0x99, 36, 127, // channel 10
          24, 0x89, 36, 64,
          ..._eot,
        ],
      ]));
      expect(s.name, 'Song');
      expect(s.tempos.single.bpm, closeTo(150, 1e-9));
      expect((s.signatures.single.num, s.signatures.single.den), (3, 4));
      expect(s.tracks.map((t) => (t.name, t.channel)), [('Song', 0), ('Song', 9)]);
      expect(_notes(s.tracks[0]), [(0, 48, 60, 100), (0, 48, 64, 90)]);
      expect(_notes(s.tracks[1]), [(48, 24, 36, 127)]);
    });

    test('format 1: PPQ rescaled, other events and unknown chunks skipped', () {
      final track = [
        0, 0xFF, 0x03, 4, ...'Bass'.codeUnits,
        0, 0xC0, 33, // program
        0, 0xB0, 7, 100, 0, 10, 64, // controllers, running
        0, 0xE0, 0, 64, // bend
        0, 0xD0, 5, // pressure
        0, 0xF0, 3, 1, 2, 0xF7, // sysex
        0x83, 0x60, 0x90, 40, 80, // delta 480
        0x81, 0x70, 0x80, 40, 0, // delta 240
        ..._eot,
      ];
      final bytes = Uint8List.fromList([
        ..._chunk('MThd', [0, 1, 0, 2, 480 >> 8, 480 & 255]),
        ..._chunk('XFIH', [1, 2, 3]),
        ..._chunk('MTrk', _eot),
        ..._chunk('MTrk', track),
        0, 0, // trailing garbage
      ]);
      final s = decodeMidi(bytes);
      expect(s.tracks.single.name, 'Bass');
      expect(_notes(s.tracks.single), [(96, 48, 40, 80)]);
      expect(s.tempos, isEmpty);
    });

    test('Latin-1 names, a longer header and SMPTE time', () {
      final body = [0, 0xFF, 0x03, 2, 0xC9, 0x21, 0, 0x90, 60, 64, 50, 0x80, 60, 0, ..._eot];
      final s = decodeMidi(Uint8List.fromList([
        ..._chunk('MThd', [0, 0, 0, 1, 256 - 25, 40, 9, 9]), // 25 fps x 40 = 1000 ticks/s
        ..._chunk('MTrk', body),
      ]));
      expect(s.tracks.single.name, 'É!');
      expect(s.tempos.single.bpm, 120);
      expect(s.tracks.single.notes.single.length, 10); // 50 ms at 120 BPM = 9.6 ticks
    });

    test('overlapping same-pitch notes keep their lengths; same instant re-hits', () {
      final s = decodeMidi(_file([
        [0, 0x90, 60, 100, 24, 60, 90, 24, 60, 0, 24, 60, 0, ..._eot],
      ]));
      expect(_notes(s.tracks.single), [(0, 48, 60, 100), (24, 48, 60, 90)]);
    });

    test('notes never closed end at the next hit, the track end or after one bar', () {
      final s = decodeMidi(_file([
        [
          0, 0x90, 60, 100, // re-hit at 48
          48, 60, 100, // no off at all: capped at one bar
          0, 62, 100, // no off: capped too
          0x87, 0x20, 64, 100, // tick 48 + 928; track ends 24 later
          24, 0xFF, 0x2F, 0,
        ],
      ]));
      expect(_notes(s.tracks.single), [
        (0, 48, 60, 100),
        (48, 384, 60, 100),
        (48, 384, 62, 100),
        (976, 24, 64, 100),
      ]);
    });

    test('one lost note-off does not disturb the later notes of that pitch', () {
      final s = decodeMidi(_file([
        [
          0, 0x90, 60, 100, // its off is missing
          for (var i = 0; i < 5; i++) ...[i == 0 ? 96 : 72, 60, 100, 24, 60, 0],
          ..._eot,
        ],
      ]));
      expect(_notes(s.tracks.single).map((n) => (n.$1, n.$2)),
          [(0, 96), (96, 24), (192, 24), (288, 24), (384, 24), (480, 24)]);
    });

    test('a stray off among overlapping notes does not shift the pairs', () {
      final s = decodeMidi(_file([
        [0, 0x90, 60, 0, 10, 60, 100, 24, 60, 0, 24, 60, 100, 24, 60, 0, ..._eot],
      ]));
      expect(_notes(s.tracks.single).map((n) => (n.$1, n.$2)), [(10, 24), (58, 24)]);
    });

    test('hits stacked on one instant without offs become one note', () {
      final s = decodeMidi(_file([
        [0, 0x90, 60, 50, 0, 60, 90, 0, 60, 70, 48, 60, 0, ..._eot],
      ]));
      expect(_notes(s.tracks.single), [(0, 48, 60, 90)]);
    });

    test('50 000 stacked note-ons decode in under a second', () {
      final body = [0, 0x90, 60, 100, for (var i = 1; i < 50000; i++) ...[1, 60, 100]];
      final open = _file([[...body, ..._eot]]);
      final closed = _file([[...body, for (var i = 0; i < 50000; i++) ...[1, 60, 0], ..._eot]]);
      final w = Stopwatch()..start();
      expect(decodeMidi(open).tracks.single.notes, hasLength(50000));
      expect(decodeMidi(closed).tracks.single.notes.first.length, 50000);
      expect(w.elapsedMilliseconds, lessThan(1000));
    });

    test('too many notes are refused', () {
      final b = _file([
        [0, 0x90, 60, 100, for (var i = 0; i < kMidiMaxNotes; i++) ...[0, 60, 100], ..._eot],
      ]);
      expect(() => decodeMidi(b), _malformed('notas demais'));
    });

    test('a signature or tempo repeated in every track counts once', () {
      final t = [0, 0xFF, 0x58, 4, 3, 2, 24, 8, 0, 0xFF, 0x51, 3, 6, 26, 128, 0, 0x90, 60, 1, 9, 60, 0, ..._eot];
      final s = decodeMidi(_file([t, t]));
      expect(s.signatures, hasLength(1));
      expect(s.tempos, hasLength(1));
    });

    test('zero-length notes get a length; a stray off is ignored', () {
      final s = decodeMidi(_file(ppq: 960, [
        [0, 0x80, 60, 0, 0, 0x90, 60, 100, 0, 60, 0, ..._eot],
      ]));
      expect(s.tracks.single.notes.single.length, greaterThanOrEqualTo(1));
    });
  });

  test('round trip: notes, velocities, names, tempos and signatures', () {
    final r = math.Random(7);
    final song = MidiSong(
      name: 'Ida e volta',
      tempos: [MidiTempo.bpm(0, 128), MidiTempo.bpm(960, 93.5)],
      signatures: const [MidiTimeSig(0, 7, 8), MidiTimeSig(672, 4, 4)],
      tracks: [
        for (var t = 0; t < 5; t++)
          MidiTrack(name: 'T$t', channel: t, notes: [
            for (var i = 0; i < 200; i++)
              MidiNote(start: i * 31, length: 1 + r.nextInt(31), pitch: r.nextInt(128), velocity: 1 + r.nextInt(127)),
          ]),
      ],
    );
    final back = decodeMidi(encodeMidi(song));
    expect(back.name, song.name);
    expect(back.tempos.map((t) => (t.tick, t.microsPerQuarter)),
        song.tempos.map((t) => (t.tick, t.microsPerQuarter)));
    expect(back.tempos.last.bpm, closeTo(93.5, 1e-3));
    expect(back.signatures.map((g) => (g.tick, g.num, g.den)), [(0, 7, 8), (672, 4, 4)]);
    expect(back.tracks.map((t) => (t.name, t.channel)), song.tracks.map((t) => (t.name, t.channel)));
    for (var t = 0; t < 5; t++) {
      expect(_notes(back.tracks[t]), _notes(song.tracks[t]));
    }
  });

  group('malformed', () {
    final good = [0, 0x90, 60, 100, 48, 60, 0, ..._eot];

    test('not a MIDI file / empty / bad header', () {
      expect(() => decodeMidi(Uint8List(0)), _malformed('não é um arquivo MIDI'));
      expect(() => decodeMidi(Uint8List.fromList('RIFF....WAVE'.codeUnits)), _malformed('não é um arquivo MIDI'));
      expect(() => decodeMidi(Uint8List.fromList(_chunk('MThd', [0, 1, 0]))), _malformed());
      expect(() => decodeMidi(_file([good], ppq: 0)), _malformed());
      expect(() => decodeMidi(_file([good], format: 2)), _malformed('formato 2'));
      expect(() => decodeMidi(_file([good], format: 7)), _malformed());
    });

    test('chunk length past the end, missing tracks', () {
      final long = Uint8List.fromList(
          [..._chunk('MThd', [0, 1, 0, 1, 0, 96]), ..._chunk('MTrk', good, length: 0x7FFFFFFF)]);
      expect(() => decodeMidi(long), _malformed('incompleto'));
      final neg = Uint8List.fromList(
          [..._chunk('MThd', [0, 1, 0, 1, 0, 96]), ..._chunk('MTrk', good, length: 0xFFFFFFFF)]);
      expect(() => decodeMidi(neg), _malformed('incompleto'));
      expect(() => decodeMidi(_file([good], count: 2)), _malformed('incompleto'));
    });

    test('missing end-of-track', () {
      expect(() => decodeMidi(_file([[0, 0x90, 60, 100, 48, 60, 0]])), _malformed('fim de faixa'));
      expect(() => decodeMidi(_file([[]])), _malformed('fim de faixa'));
    });

    test('huge deltas', () {
      expect(() => decodeMidi(_file([[0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x90, 60, 1, ..._eot]])), _malformed());
      expect(() => decodeMidi(_file([[0xFF, 0xFF, 0xFF, 0x7F, 0x90, 60, 1, ..._eot]])), _malformed('longo'));
    });

    test('data without a status, bad data bytes, unknown status, long meta', () {
      expect(() => decodeMidi(_file([[0, 60, 100, ..._eot]])), _malformed());
      expect(() => decodeMidi(_file([[0, 0x90, 0x90, 100, ..._eot]])), _malformed());
      expect(() => decodeMidi(_file([[0, 0xF4, ..._eot]])), _malformed());
      expect(() => decodeMidi(_file([[0, 0xFF, 0x01, 0x7F, 1, 2]])), _malformed());
    });

    test('every truncation and random corruption is a MidiFormatException or a song', () {
      final whole = encodeMidi(MidiSong(tempos: [MidiTempo.bpm(0, 120)], tracks: [
        for (var t = 0; t < 3; t++)
          MidiTrack(name: 'T$t', channel: t, notes: [
            for (var i = 0; i < 8; i++) MidiNote(start: i * 24, length: 24, pitch: 60 + i, velocity: 90),
          ]),
      ]));
      for (var n = 0; n < whole.length; n++) {
        expect(() => decodeMidi(Uint8List.sublistView(whole, 0, n)), _malformed(), reason: 'cut at $n');
      }
      final r = math.Random(3);
      for (var i = 0; i < 3000; i++) {
        final b = Uint8List.fromList(whole);
        for (var k = 0; k < 3; k++) {
          b[r.nextInt(b.length)] = r.nextInt(256);
        }
        try {
          decodeMidi(b);
        } on MidiFormatException {
          // fine
        }
      }
    });
  });
}
