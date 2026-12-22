import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/templates.dart';

import 'fake_engine.dart';

/// Features of different plans in one project, through every way it is stored.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('musian_all'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  (ProviderContainer, FakeEngine) app() {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() async => Directory('${dir.path}/data')),
      projectCacheRootProvider.overrideWithValue(() async => Directory('${dir.path}/cache')),
      projectSavePickerProvider.overrideWithValue((_) async => '${dir.path}/tudo.musian'),
      windowTitleProvider.overrideWithValue((_) {}),
    ]);
    c.read(projectFileProvider);
    return (c, fake);
  }

  /// A tempo ramp and a step, signatures, loop markers, a stretched audio clip
  /// between two frames of the grid and effects 7-16.
  Future<void> fill(ProviderContainer c) async {
    final wav = File('${dir.path}/loop 120bpm.wav')
      ..writeAsBytesSync([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits]);
    final ps = c.read(projectProvider.notifier);
    ps.setBpm(133);
    await ps.addFile(wav.path);
    final rack = c.read(channelRackProvider.notifier)..addSynthUndoable();
    rack.toggleStep(c.read(channelRackProvider).single.id, 0);
    c.read(patternsProvider.notifier).paintClip(2, ps.tickFrames(768));
    final autos = c.read(automationsProvider.notifier)..createTempoClip();
    autos.setPoints(c.read(automationsProvider).single.id, [
      AutoPoint(0, tempoNorm(133)),
      AutoPoint(500, tempoNorm(71.3), type: CurveType.hold),
      AutoPoint(1536, tempoNorm(160)),
    ]);
    c.read(markersProvider.notifier)
      ..add(0, type: MarkerType.timeSig, num: 7, den: 8)
      ..add(672, type: MarkerType.timeSig, num: 3, den: 4)
      ..add(336, type: MarkerType.loopStart)
      ..add(960, type: MarkerType.loopEnd);
    final audio = ps.allClips.firstWhere((x) => !x.isPattern && !x.isAutomation).info;
    c.read(historyProvider.notifier).run(
        MoveClipCommand(audio.id, audio.trackId, audio.startFrame, audio.trackId, ps.tickFrames(500)));
    final mixer = c.read(mixerProvider.notifier);
    for (var type = 7; type <= 16; type++) {
      final i = 1 + (type - 7) ~/ 5, k = (type - 7) % 5;
      expect(mixer.setFx(i, k, type), isTrue);
      final n = c.read(mixerProvider)[i].slots[k].params.length;
      for (var p = 0; p < n; p++) {
        mixer.applyFxParam(i, k, p, (0.35 + 0.43 * p) % 1);
      }
      mixer.applyFxMix(i, k, type / 20);
    }
  }

  // Sample files move into a cache folder on opening.
  String doc(ProviderContainer c) => jsonEncode(captureDocument(c).toJson()..remove('samples'));

  /// What the engine was told: the tempo map, bars, loop and placed clips.
  Object heard(FakeEngine f) => (
        f.tempoMap.toString(),
        f.timeSigs.toString(),
        f.loopRegion,
        (f.clips.values.map((c) => c.startFrame).toList()..sort()).toString(),
      );

  test('save, autosave recovery and a template keep every feature', () async {
    final (a, fa) = app();
    await a.read(autosaveProvider.notifier).start();
    await fill(a);
    final want = doc(a), sound = heard(fa);
    expect(fa.tempoMap, hasLength(greaterThan(2)));
    expect(fa.timeSigs, hasLength(2));
    expect(fa.loopRegion, isNotNull);
    expect(captureDocument(a).tracks.expand((t) => t.clips).where((x) => x.at != null), hasLength(1));
    expect(captureDocument(a).mixer.expand((i) => i.fx).map((x) => x.type), [for (var t = 7; t <= 16; t++) t]);
    expect(kFxTypes.length, 16);

    void same(ProviderContainer c, FakeEngine f, String how) {
      expect(doc(c), want, reason: how);
      expect(heard(f), sound, reason: how);
    }

    expect(await a.read(templatesProvider.notifier).save('Tudo'), TemplateSave.saved);
    expect(await a.read(autosaveProvider.notifier).now(), isTrue);
    a.dispose(); // the process dies with unsaved work

    final (b, fb) = app();
    addTearDown(b.dispose);
    await b.read(autosaveProvider.notifier).start();
    expect(await b.read(autosaveProvider.notifier).recover(b.read(autosaveProvider).offers.single), isTrue);
    same(b, fb, 'recovered');
    expect(await b.read(projectFileProvider.notifier).saveAs(), isTrue);

    final (c, fc) = app();
    addTearDown(c.dispose);
    expect(await c.read(projectFileProvider.notifier).open('${dir.path}/tudo.musian'), isTrue);
    same(c, fc, 'opened');

    final (d, fd) = app();
    addTearDown(d.dispose);
    await d.read(templatesProvider.notifier).refresh();
    expect(await d.read(templatesProvider.notifier).open(d.read(templatesProvider).single), isTrue);
    same(d, fd, 'template');
  });
}
