import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:musian/state/visuals.dart';

const _rate = 48000;

/// The app's own fonts instead of the test's boxes.
Future<void> loadTestFonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  // The icons, from the Flutter that runs the test.
  final flutter = Platform.environment['FLUTTER_ROOT'];
  if (flutter != null) {
    await load('MaterialIcons', '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  }
  await load('JetBrainsMono', 'assets/fonts/JetBrainsMono-Regular.ttf');
  await load('Segoe UI Variable', r'C:\Windows\Fonts\segoeui.ttf');
  await load('Segoe UI', r'C:\Windows\Fonts\seguisym.ttf'); // the fallback: signs such as ▾
}

/// A short loop: kick, bass, a wide chord and hats at 120 BPM.
Float32List song(int from, int frames) {
  final out = Float32List(frames * 2), noise = math.Random(from);
  for (var i = 0; i < frames; i++) {
    final t = (from + i) / _rate, beat = t % .5, off = (t + .25) % .5;
    double s(double hz, [double ph = 0]) => math.sin(2 * math.pi * hz * t + ph);
    final kick = math.sin(2 * math.pi * (50 * beat + 6 * (1 - math.exp(-beat * 30)))) * math.exp(-beat * 9) * .55;
    final bass = (s(55) + .5 * s(110) + .25 * s(165)) * .16 * (1 - math.exp(-beat * 20));
    var l = 0.0, r = 0.0;
    for (final (k, hz) in const [220.0, 277.2, 329.6, 440.0, 659.3, 1318.5].indexed) {
      l += s(hz, k * .7) * .045;
      r += s(hz * 1.003, k * 1.9) * .045;
    }
    final hat = (noise.nextDouble() - .5) * math.exp(-off * 45) * .30;
    out[i * 2] = kick + bass + l + hat;
    out[i * 2 + 1] = kick + bass + r + hat * .6;
  }
  return out;
}

/// The engine's spectrum in small: Hann window, a direct transform per bin.
Float32List spectrumOf(StereoHistory h, int size) {
  final x = Float64List(size);
  for (var i = 0; i < size; i++) {
    final w = (1 - math.cos(2 * math.pi * i / size)) * 2 / size;
    x[i] = math.max(0, h.end - size + i) == 0 ? 0 : h.left(h.end - size + i) * w;
  }
  final out = Float32List(kSpectrumBins);
  for (var b = 0; b < kSpectrumBins; b++) {
    final c = 2 * math.cos(2 * math.pi * hzOfBin(b.toDouble()) / _rate);
    var s1 = 0.0, s2 = 0.0;
    for (var i = 0; i < size; i++) {
      final s = x[i] + c * s1 - s2;
      s2 = s1;
      s1 = s;
    }
    out[b] = dbOf(math.sqrt(math.max(0, s1 * s1 + s2 * s2 - c * s1 * s2)));
  }
  return out;
}

/// Plays [song] to the models as the hub would. The transform is slow: it is
/// made for every third frame.
VisualFrame playSong(List<VisualModel> models, {double seconds = 2}) {
  final f = VisualFrame(_rate)..alive = 1;
  final sizes = {for (final m in models) if (m.fftSize > 0) m.fftSize};
  f.loudness = (
    live: true, momentary: -13.8, shortTerm: -14.6, integrated: -14.9, truePeak: -.7, //
    peakL: -1.1, peakR: -1.4, rmsL: -15.2, rmsR: -15.6,
  );
  for (var k = 0; k * 800 < seconds * _rate; k++) {
    final x = song(k * 800, 800);
    f
      ..fresh = 800
      ..peak = f.history.add(x)
      ..loudEnd = f.history.end;
    if (k % 3 == 0) {
      for (final s in sizes) {
        f.spectra[s] = spectrumOf(f.history, s);
      }
    }
    for (final m in models) {
      m.onFrame(f, 800 / _rate);
    }
  }
  return f;
}
