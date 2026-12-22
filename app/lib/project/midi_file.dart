import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Standard MIDI File codec (formats 0/1 read, format 1 written). Every tick
/// here is at the app's PPQ ([kMidiPpq]); other divisions are rescaled.
const kMidiPpq = 96;

/// Longest song accepted (10 000 bars of 4/4): a corrupt delta time must not
/// become thousands of patterns.
const kMidiMaxTicks = 10000 * 4 * kMidiPpq;

/// A note that is never closed lasts at most this long (one bar of 4/4).
const kMidiOpenNoteTicks = 4 * kMidiPpq;

const _kDefaultMicros = 500000; // 120 BPM

/// The file cannot be read; [message] is shown to the user.
class MidiFormatException implements Exception {
  const MidiFormatException(this.message);
  final String message;
  @override
  String toString() => 'MidiFormatException: $message';
}

class MidiNote {
  const MidiNote({required this.start, required this.length, required this.pitch, required this.velocity});
  final int start, length, pitch;

  /// 1..127.
  final int velocity;
}

/// The notes of one MIDI channel of one track.
class MidiTrack {
  const MidiTrack({this.name = '', this.channel = 0, this.notes = const []});
  final String name;

  /// 0..15 (9 = drums by convention).
  final int channel;
  final List<MidiNote> notes;
}

class MidiTempo {
  const MidiTempo(this.tick, this.microsPerQuarter);
  MidiTempo.bpm(this.tick, double bpm) : microsPerQuarter = (60e6 / bpm).round().clamp(1, 0xFFFFFF);
  final int tick, microsPerQuarter;
  double get bpm => 60e6 / microsPerQuarter;
}

class MidiTimeSig {
  const MidiTimeSig(this.tick, this.num, this.den);
  final int tick, num;

  /// A power of two.
  final int den;
}

class MidiSong {
  const MidiSong({
    this.name = '',
    this.tempos = const [],
    this.signatures = const [],
    this.tracks = const [],
    this.endTick = 0,
  });
  final String name;
  final List<MidiTempo> tempos;
  final List<MidiTimeSig> signatures;

  /// Only tracks with notes when decoded.
  final List<MidiTrack> tracks;

  /// The song lasts at least this long when encoded (trailing silence).
  final int endTick;
}

// ---- encode ----

/// [song] as a format 1 file: a conductor track (name, signatures, tempos)
/// and one track per [MidiSong.tracks] entry.
Uint8List encodeMidi(MidiSong song) {
  final out = BytesBuilder();
  void chunk(String tag, List<int> body) {
    out
      ..add(ascii.encode(tag))
      ..add(_u32(body.length))
      ..add(body);
  }

  final n = song.tracks.length + 1;
  chunk('MThd', [0, 1, n >> 8 & 0xFF, n & 0xFF, 0, kMidiPpq]);
  final conductor = <_Event>[
    for (final g in song.signatures)
      _Event(g.tick, 0, [0xFF, 0x58, 4, g.num & 0xFF, g.den.bitLength - 1, 24, 8]),
    for (final t in song.tempos)
      _Event(t.tick, 1, [
        0xFF, 0x51, 3,
        t.microsPerQuarter >> 16 & 0xFF, t.microsPerQuarter >> 8 & 0xFF, t.microsPerQuarter & 0xFF,
      ]),
  ];
  chunk('MTrk', _trackBody(song.name, conductor, song.endTick));
  for (final t in song.tracks) {
    final ch = t.channel & 0x0F;
    chunk(
        'MTrk',
        _trackBody(t.name, [
          for (final x in t.notes) ...[
            _Event(x.start, 1, [0x90 | ch, x.pitch & 0x7F, x.velocity.clamp(1, 127)]),
            // Offs come first at a tick, so a repeated note is not cut.
            _Event(x.start + math.max(1, x.length), 0, [0x80 | ch, x.pitch & 0x7F, 0]),
          ],
        ], song.endTick));
  }
  return out.takeBytes();
}

class _Event {
  _Event(this.tick, this.order, this.bytes);
  final int tick, order;
  final List<int> bytes;
}

List<int> _u32(int v) => [v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF];

void _addVlq(List<int> out, int v) {
  for (var shift = 21; shift > 0; shift -= 7) {
    if (v >> shift != 0) out.add(v >> shift & 0x7F | 0x80);
  }
  out.add(v & 0x7F);
}

List<int> _trackBody(String name, List<_Event> events, int endTick) {
  final out = <int>[];
  if (name.isNotEmpty) {
    final b = utf8.encode(name);
    out.addAll([0, 0xFF, 0x03]);
    _addVlq(out, b.length);
    out.addAll(b);
  }
  // Stable order: List.sort is not, so ties fall back to the input order.
  final order = [for (var i = 0; i < events.length; i++) i]..sort((a, b) {
      final x = events[a], y = events[b];
      if (x.tick != y.tick) return x.tick.compareTo(y.tick);
      return x.order != y.order ? x.order.compareTo(y.order) : a.compareTo(b);
    });
  var at = 0;
  for (final i in order) {
    _addVlq(out, events[i].tick - at);
    at = events[i].tick;
    out.addAll(events[i].bytes);
  }
  _addVlq(out, math.max(0, endTick - at));
  return out..addAll(const [0xFF, 0x2F, 0]);
}

// ---- decode ----

const _kNotMidi = 'Isto não é um arquivo MIDI';
const _kTruncated = 'Arquivo MIDI incompleto';
const _kCorrupt = 'Arquivo MIDI corrompido';

/// Parses a format 0/1 file: one [MidiTrack] per track and MIDI channel with
/// notes, sorted by start. Throws [MidiFormatException].
MidiSong decodeMidi(Uint8List bytes) {
  final r = _Reader(bytes, 0, bytes.length);
  if (bytes.length < 8 || r.tag() != 'MThd') throw const MidiFormatException(_kNotMidi);
  final headerLength = r.u32();
  if (headerLength < 6) throw const MidiFormatException(_kCorrupt);
  final h = r.sub(headerLength);
  final format = h.u16(), count = h.u16(), division = h.u16();
  if (format == 2) throw const MidiFormatException('Arquivos MIDI de formato 2 não são suportados');
  if (format > 2) throw const MidiFormatException(_kCorrupt);

  final double ppq;
  final smpte = division & 0x8000 != 0;
  if (smpte) {
    // Real time: ticks per second, read as a constant 120 BPM.
    final code = 256 - (division >> 8);
    final fps = code == 29 ? 30000 / 1001 : code.toDouble();
    ppq = fps * (division & 0xFF) * _kDefaultMicros / 1e6;
  } else {
    ppq = division.toDouble();
  }
  if (ppq <= 0) throw const MidiFormatException(_kCorrupt);

  final tempos = <MidiTempo>[];
  final sigs = <MidiTimeSig>[];
  final tracks = <MidiTrack>[];
  var name = '';
  for (var i = 0; i < count;) {
    final tag = r.tag();
    final body = r.sub(r.u32());
    if (tag != 'MTrk') continue; // unknown chunks are skipped
    final t = _readTrack(body, ppq);
    if (!smpte) tempos.addAll(t.tempos);
    sigs.addAll(t.signatures);
    if (i == 0) name = t.name;
    for (final ch in t.notes.keys.toList()..sort()) {
      tracks.add(MidiTrack(name: t.name, channel: ch, notes: t.notes[ch]!));
    }
    i++;
  }
  tempos.sort((a, b) => a.tick.compareTo(b.tick));
  sigs.sort((a, b) => a.tick.compareTo(b.tick));
  return MidiSong(name: name, tempos: tempos, signatures: sigs, tracks: tracks);
}

typedef _TrackData = ({
  String name,
  List<MidiTempo> tempos,
  List<MidiTimeSig> signatures,
  Map<int, List<MidiNote>> notes,
});

/// A sounding (or finished) note while reading.
class _Open {
  _Open(this.start, this.pitch, this.velocity);
  final int start, pitch, velocity;
  int? end;
}

_TrackData _readTrack(_Reader r, double ppq) {
  var name = '';
  final tempos = <MidiTempo>[];
  final sigs = <MidiTimeSig>[];
  final all = <int, List<_Open>>{}; // channel -> notes in onset order
  final open = <int, List<_Open>>{}; // channel << 7 | pitch -> sounding, oldest first
  var raw = 0, tick = 0, status = 0;
  while (true) {
    if (r.atEnd) throw const MidiFormatException('Arquivo MIDI incompleto (sem fim de faixa)');
    raw += r.vlq();
    final t = raw * kMidiPpq / ppq;
    if (t > kMidiMaxTicks) throw const MidiFormatException('Arquivo MIDI longo demais ou corrompido');
    tick = t.round();
    if (r.peek() >= 0x80) {
      final s = r.u8();
      if (s == 0xFF) {
        final type = r.u8();
        final d = r.sub(r.vlq());
        if (type == 0x2F) break;
        switch (type) {
          case 0x03 when name.isEmpty:
            name = _text(d.rest());
          case 0x51 when d.length >= 3:
            final us = d.u8() << 16 | d.u16();
            if (us > 0) tempos.add(MidiTempo(tick, us));
          case 0x58 when d.length >= 2:
            final num = d.u8(), pow = d.u8();
            if (num > 0 && pow <= 7) sigs.add(MidiTimeSig(tick, num, 1 << pow));
        }
        continue;
      }
      if (s == 0xF0 || s == 0xF7) {
        r.sub(r.vlq());
        continue;
      }
      if (s > 0xF0) throw const MidiFormatException(_kCorrupt);
      status = s;
    }
    if (status == 0) throw const MidiFormatException(_kCorrupt); // running status with nothing before
    final kind = status & 0xF0, ch = status & 0x0F;
    final a = r.data();
    if (kind == 0xC0 || kind == 0xD0) continue;
    final b = r.data();
    if (kind != 0x80 && kind != 0x90) continue;
    final sounding = open.putIfAbsent(ch << 7 | a, () => []);
    if (kind == 0x90 && b > 0) {
      final n = _Open(tick, a, b);
      sounding.add(n);
      all.putIfAbsent(ch, () => []).add(n);
    } else if (sounding.isNotEmpty) {
      sounding.removeAt(0).end = tick; // the oldest hit of this pitch
    }
  }
  return (
    name: name,
    tempos: tempos,
    signatures: sigs,
    notes: {for (final e in all.entries) e.key: _close(e.value, tick)},
  );
}

/// Finished notes; one never closed ends at the next hit of its pitch or the
/// end of the track, at most [kMidiOpenNoteTicks] long.
List<MidiNote> _close(List<_Open> notes, int trackEnd) {
  final next = <int, int>{}; // pitch -> onset of the following later hit
  final last = <int, int>{}; // pitch -> onset of the hit just visited
  final out = <MidiNote>[];
  for (final n in notes.reversed) {
    final l = last[n.pitch];
    if (l != null && l > n.start) next[n.pitch] = l;
    last[n.pitch] = n.start;
    var end = n.end;
    if (end == null) {
      end = math.min(next[n.pitch] ?? trackEnd, n.start + kMidiOpenNoteTicks);
      if (end <= n.start) end = n.start + kMidiPpq ~/ 4;
    }
    out.add(MidiNote(
        start: n.start, length: math.max(1, end - n.start), pitch: n.pitch, velocity: n.velocity));
  }
  return List.unmodifiable(out.reversed);
}

/// UTF-8, or Latin-1 when it is not valid; control characters removed.
String _text(Uint8List b) {
  String s;
  try {
    s = utf8.decode(b);
  } on FormatException {
    s = latin1.decode(b);
  }
  return s.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ').trim();
}

/// Bounds-checked big-endian reader over `[_at, _end)` of [_b].
class _Reader {
  _Reader(this._b, this._at, this._end);
  final Uint8List _b;
  int _at;
  final int _end;

  int get length => _end - _at;
  bool get atEnd => _at >= _end;

  void _need(int n) {
    if (n > length) throw const MidiFormatException(_kTruncated);
  }

  int peek() {
    _need(1);
    return _b[_at];
  }

  int u8() {
    _need(1);
    return _b[_at++];
  }

  int u16() => u8() << 8 | u8();
  int u32() => u16() << 16 | u16();
  String tag() => String.fromCharCodes([u8(), u8(), u8(), u8()]);

  /// A data byte (0..127).
  int data() {
    final v = u8();
    if (v > 0x7F) throw const MidiFormatException(_kCorrupt);
    return v;
  }

  int vlq() {
    var v = 0;
    for (var i = 0; i < 4; i++) {
      final b = u8();
      v = v << 7 | b & 0x7F;
      if (b < 0x80) return v;
    }
    throw const MidiFormatException(_kCorrupt);
  }

  /// The next [n] bytes as their own reader; this one moves past them.
  _Reader sub(int n) {
    _need(n);
    final r = _Reader(_b, _at, _at + n);
    _at += n;
    return r;
  }

  Uint8List rest() => Uint8List.sublistView(_b, _at, _end);
}
