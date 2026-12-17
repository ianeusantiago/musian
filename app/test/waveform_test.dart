import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musian/ui/widgets/waveform.dart';

Float32List _bins(List<double> halfRanges) {
  final out = Float32List(halfRanges.length * 2);
  for (var i = 0; i < halfRanges.length; i++) {
    out[i * 2] = -halfRanges[i];
    out[i * 2 + 1] = halfRanges[i];
  }
  return out;
}

void main() {
  test('silent input gives zero peaks', () {
    final cols = waveColumns(_bins(List.filled(64, 0)), 32);
    expect(cols.every((c) => c.peak == 0 && c.rms == 0), isTrue);
  });

  test('full scale gives peak 1', () {
    final cols = waveColumns(_bins(List.filled(64, 1)), 16);
    for (final c in cols) {
      expect(c.peak, 1.0);
      expect(c.rms, inInclusiveRange(0.0, 1.0));
    }
  });

  test('louder bin is taller', () {
    final cols = waveColumns(_bins([0.2, 0.9]), 2);
    expect(cols[1].peak, greaterThan(cols[0].peak));
    expect(cols[1].rms, greaterThan(cols[0].rms));
  });

  test('output length equals width', () {
    expect(waveColumns(_bins(List.filled(10, .5)), 37).length, 37);
    expect(waveColumns(_bins(List.filled(100, .5)), 7).length, 7);
    expect(waveColumns(Float32List(0), 5).length, 5);
  });
}
