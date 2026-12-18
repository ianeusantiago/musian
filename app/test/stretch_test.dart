import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/settings.dart';

import 'fake_engine.dart';

(FakeEngine, ProviderContainer) _setup() {
  final fake = FakeEngine();
  final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
  addTearDown(c.dispose);
  c.read(projectProvider);
  return (fake, c);
}

ClipModel _clip(ProviderContainer c) => c.read(projectProvider).tracks.single.clips.single;

void main() {
  test('BPM parsed from file names', () {
    expect(bpmFromFileName('C:/s/loop 90bpm.wav'), 90);
    expect(bpmFromFileName('/s/Drums_128 BPM.flac'), 128);
    expect(bpmFromFileName('/s/kick.wav'), isNull);
    expect(bpmFromFileName('/s/x 10bpm.wav'), isNull); // < 20
    expect(bpmFromFileName('/s/x 1200bpm.wav'), isNull); // 4 digits
    expect(bpmFromFileName('/120bpm/kick.wav'), isNull); // folder ignored
  });

  test('"loop 90bpm.wav" sets original 90 on the clip; "kick.wav" sets none', () async {
    final (fake, c) = _setup();
    await c.read(projectProvider.notifier).addFile('C:/s/loop 90bpm.wav');
    final id = _clip(c).info.id;
    expect(fake.originalBpm[(id, false)], 90);
    expect(_clip(c).originalBpm, 90);
    await c.read(projectProvider.notifier).addFile('C:/s/kick.wav');
    expect(fake.originalBpm.length, 1);
  });

  test('channel rack add parses BPM too', () async {
    final (fake, c) = _setup();
    final id = await c.read(channelRackProvider.notifier).add('/s/loop 90bpm.wav');
    expect(fake.originalBpm[(id, true)], 90);
    await c.read(channelRackProvider.notifier).add('/s/kick.wav');
    expect(fake.originalBpm.length, 1);
  });

  test('settings toggle calls setStretchEnabled', () {
    final (fake, c) = _setup();
    expect(fake.stretchEnabled, isTrue); // pushed at startup
    c.read(settingsProvider.notifier).setStretchSamplesToBpm(false);
    expect(fake.stretchCalls, [true, false]);
  });

  test('clip width shrinks when BPM rises (after the stretch swap)', () async {
    final (fake, c) = _setup();
    await c.read(projectProvider.notifier).addFile('/s/loop 120bpm.wav');
    expect(_clip(c).info.lengthFrames, 96000);
    c.read(projectProvider.notifier).setBpm(160);
    c.read(projectProvider.notifier).tick(); // generation bumped by the worker
    expect(_clip(c).info.lengthFrames, 72000);
    expect(_clip(c).bufferFrames, 72000);
    // Turning stretch off restores the original width.
    c.read(settingsProvider.notifier).setStretchSamplesToBpm(false);
    c.read(projectProvider.notifier).tick();
    expect(_clip(c).info.lengthFrames, 96000);
  });

  test('undo of trim after a BPM change rescales to the new buffer', () async {
    final (fake, c) = _setup();
    await c.read(projectProvider.notifier).addFile('/s/loop 120bpm.wav');
    final id = _clip(c).info.id;
    final h = c.read(historyProvider.notifier);
    expect(h.run(TrimClipCommand(id, (start: 0, offset: 0, length: 96000),
        (start: 0, offset: 24000, length: 48000))), isTrue);
    c.read(projectProvider.notifier).setBpm(160); // buffer 96000 -> 72000
    expect(_clip(c).bufferFrames, 72000);
    await h.undo();
    expect(_clip(c).offsetFrames, 0);
    expect(_clip(c).info.lengthFrames, 72000);
    expect(fake.clipRegion(id), (offset: 0, length: 72000, bufferFrames: 72000));
    h.redo();
    expect(fake.clipRegion(id), (offset: 18000, length: 36000, bufferFrames: 72000));
  });

  test('undo of slice after a BPM change restores the full scaled length', () async {
    final (fake, c) = _setup();
    await c.read(projectProvider.notifier).addFile('/s/loop 120bpm.wav');
    final id = _clip(c).info.id;
    final h = c.read(historyProvider.notifier);
    h.run(SliceClipCommand(id, 48000));
    c.read(projectProvider.notifier).setBpm(160);
    await h.undo();
    expect(fake.clipRegion(id)?.length, 72000);
  });
}
