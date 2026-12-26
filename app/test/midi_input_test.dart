import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/project_state.dart';

import 'fake_engine.dart';

ProviderContainer container(FakeEngine fake) => ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);

const keys = (id: 'keys', name: 'Teclas');
const pads = (id: 'pads', name: 'Pads');

void main() {
  // Plays [body] with the scan and the poll on fake time.
  void run(String name, void Function(WidgetTester t, FakeEngine fake, ProviderContainer c, MidiInputs m) body) {
    testWidgets(name, (t) async {
      final fake = FakeEngine();
      final c = container(fake);
      body(t, fake, c, c.read(midiInputsProvider.notifier));
      c.dispose();
    });
  }

  Future<void> pass(WidgetTester t, int ms) => t.pump(Duration(milliseconds: ms));

  testWidgets('a keyboard plugged in is opened, with its curve and bend range', (t) async {
    final fake = FakeEngine()..midiDevices = [keys];
    final c = container(fake);
    final m = c.read(midiInputsProvider.notifier)..start();
    await pass(t, 3100);
    expect(fake.calls, containsAllInOrder(['midiOpen:keys', 'midiConfig:1:1:2.0']));
    final d = c.read(midiInputsProvider).single;
    expect((d.id, d.name, d.handle, d.on, d.curve, d.bend), ('keys', 'Teclas', 1, true, MidiCurve.linear, 2.0));

    m.setCurve('keys', MidiCurve.hard);
    m.setBend('keys', 12);
    expect(fake.calls.last, 'midiConfig:1:2:12.0');

    // Out and in: a new handle gets the settings again.
    fake.midiDevices = [];
    await pass(t, 3100);
    expect(c.read(midiInputsProvider), isEmpty);
    fake.midiDevices = [keys];
    fake.calls.clear();
    await pass(t, 3100);
    expect(fake.calls, containsAllInOrder(['midiOpen:keys', 'midiConfig:2:2:12.0']));
    expect(c.read(midiInputsProvider).single.handle, 2);
    c.dispose();
  });

  testWidgets('a device switched off stays closed, also when plugged in again', (t) async {
    final fake = FakeEngine()..midiDevices = [keys, pads];
    final c = container(fake);
    final m = c.read(midiInputsProvider.notifier)..start();
    await pass(t, 3100);
    m.setOn('pads', false);
    expect(fake.calls.last, 'midiClose:2');
    expect(c.read(appSettingsProvider).get<Map<String, Object?>>('midi', 'devices', const {})['pads'], isNotNull);
    fake.calls.clear();
    await pass(t, 6000);
    expect(fake.calls.where((x) => x.contains('pads')), isEmpty);
    m.setOn('pads', true);
    expect(fake.calls, contains('midiOpen:pads'));
    c.dispose();
  });

  testWidgets('one held by another program says so once and is tried again', (t) async {
    final fake = FakeEngine()
      ..midiDevices = [keys]
      ..midiBusy.add('keys');
    final c = container(fake);
    c.read(midiInputsProvider.notifier).start();
    await pass(t, 3100);
    expect(c.read(hintProvider), contains('Outro programa'));
    expect(c.read(midiInputsProvider).single.busy, isTrue);
    await pass(t, 4100); // the hint goes and does not come back
    expect(c.read(hintProvider), isNull);
    fake.midiBusy.clear();
    await pass(t, 1600);
    expect(c.read(midiInputsProvider).single.handle, greaterThan(0));
    expect(c.read(midiInputsProvider).single.busy, isFalse);
    c.dispose();
  });

  testWidgets('events reach every listener in order; nothing polls without a reason', (t) async {
    final fake = FakeEngine();
    final c = container(fake);
    final m = c.read(midiInputsProvider.notifier)..start();
    final a = <int>[], b = <int>[];
    m.addListener((e) => a.add(e.data));
    void onB(MidiEvent e) => b.add(e.data);
    m.addListener(onB);
    await pass(t, 2000);
    fake.midiQueue.add(const MidiEvent(type: MidiEventType.controller, data: 1));
    await pass(t, 200);
    expect(a, isEmpty);
    m.keepPolling('test', true);
    await pass(t, 20);
    expect([a, b], [[1], [1]]);
    m.removeListener(onB);
    fake.midiQueue.addAll(const [
      MidiEvent(type: MidiEventType.controller, data: 2),
      MidiEvent(type: MidiEventType.noteOn, data: 3),
    ]);
    await pass(t, 20);
    expect([a, b], [[1, 2, 3], [1]]);
    // What the engine still tells after the last reason went is read.
    m.keepPolling('test', false);
    fake.midiQueue.add(const MidiEvent(type: MidiEventType.noteOff, data: 4));
    await pass(t, 20);
    expect(a.last, 4);
    c.dispose();
  });

  run('the devices play the selected channel', (t, fake, c, m) {
    expect(fake.midiTarget, 0);
    final rack = c.read(channelRackProvider.notifier);
    final a = rack.addSynth(), b = rack.addSynth();
    c.read(selectedChannelProvider.notifier).select(b);
    c.read(selectedChannelModelProvider);
    c.read(midiInputsProvider);
    expect(fake.midiTarget, b);
    c.read(selectedChannelProvider.notifier).select(a);
    c.read(selectedChannelModelProvider);
    expect(fake.midiTarget, a);
    rack.applyRemove(a);
    c.read(selectedChannelModelProvider);
    expect(fake.midiTarget, 0);
  });

  test('settings that come after a slow start: a switched-off input closes, the others get theirs', () async {
    final dir = Directory.systemTemp.createTempSync('musian_midi_late');
    addTearDown(() => dir.deleteSync(recursive: true));
    ProviderContainer app(FakeEngine fake) {
      final c = ProviderContainer(overrides: [
        engineProvider.overrideWithValue(fake),
        appDataRootProvider.overrideWithValue(() async => dir),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    final a = app(FakeEngine()..midiDevices = [keys, pads]);
    await a.read(appSettingsProvider.notifier).load();
    a.read(midiInputsProvider.notifier)
      ..setOn('keys', false)
      ..setCurve('pads', MidiCurve.hard);
    await a.read(appSettingsProvider.notifier).close();

    final fake = FakeEngine()..midiDevices = [keys, pads];
    final c = app(fake);
    c.read(midiInputsProvider.notifier).start();
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    expect(fake.openMidi.values, ['keys', 'pads']);
    await c.read(appSettingsProvider.notifier).load();
    expect(fake.openMidi.values, ['pads']);
    expect([for (final d in c.read(midiInputsProvider)) (d.on, d.handle, d.curve)],
        [(false, 0, MidiCurve.linear), (true, 2, MidiCurve.hard)]);
    expect(fake.calls.last, 'midiConfig:2:2:2.0');
  });

  test('damaged settings fall back to the defaults', () {
    expect(MidiDeviceSettings.from('x'), const MidiDeviceSettings());
    expect(MidiDeviceSettings.from({'on': 3, 'curve': 9, 'bend': -4}), const MidiDeviceSettings(bend: 0));
    expect(MidiDeviceSettings.from({'on': false, 'curve': 2, 'bend': 99}),
        const MidiDeviceSettings(on: false, curve: 2, bend: 24));
  });
}
