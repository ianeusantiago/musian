import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';
import 'mem_preset_store.dart';

const _kit = 'C:/packs/Presets/Instrumentos/Drum Pads/Kit.musianpreset';

/// A Drum Pads preset with samples, opened from each place while the user goes
/// on editing and undoing.
void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late ChannelRack rack;
  late History history;

  Future<void> start(WidgetTester tester) async {
    fake = FakeEngine();
    final spec = instrumentOfType(kDrumPadsType)!;
    final store = MemPresetStore();
    store.files[_kit] = Preset(path: _kit, kind: PresetKind.instrument, type: kDrumPadsType, data: {
      'params': spec.defaults,
      'pads': [
        for (final (i, s) in ['/k/a.wav', '/k/b.wav'].indexed)
          {
            'pad': i,
            'layers': [
              {'layer': 0, 'sample': s},
            ],
          },
      ],
    });
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      presetStoreProvider.overrideWithValue(store),
      folderPickerProvider.overrideWithValue(() async => 'C:/packs'),
      folderReaderProvider.overrideWithValue(
          (_) async => (entries: [(name: 'Kit.musianpreset', path: _kit, folder: false)], failed: false)),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    addTearDown(c.dispose);
    rack = c.read(channelRackProvider.notifier);
    history = c.read(historyProvider.notifier);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await c.read(browserProvider.notifier).addPack();
    await tester.pumpAndSettle();
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  List<ChannelModel> channels() => c.read(channelRackProvider);
  List<String?> samples(int id) => [for (final p in rack.byId(rack.resolve(id))!.pads.take(2)) p.first?.path];
  final row = find.descendant(of: find.byKey(const Key('browserTree')), matching: find.text('Kit'));

  void mirrored() {
    expect(fake.channels, {for (final m in channels()) m.id});
    expect({
      for (final e in fake.padLayers.entries)
        if (fake.channels.contains(e.key.$1)) e.key: e.value.$1,
    }, {
      for (final m in channels())
        for (final (i, p) in m.pads.indexed)
          for (final (k, l) in p.layers.indexed)
            if (l != null) (m.id, i, k): l.path,
    });
  }

  Future<void> fromBrowser(WidgetTester tester) async {
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(row);
    await tester.pump();
  }

  Future<void> fromF8(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-inst.drumpads')));
    await tester.pump();
  }

  Future<void> undoKey(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  /// Everything undone gives the empty rack, everything redone the same one.
  Future<void> thereAndBack(WidgetTester tester) async {
    List<Object> shape() => [for (final m in channels()) (m.name, m.volume, '${samples(m.id)}')];
    fake.padGate = null;
    final want = shape(), depth = history.depth;
    await history.goTo(0);
    await tester.pumpAndSettle();
    expect(channels(), isEmpty);
    await history.goTo(depth);
    await tester.pumpAndSettle();
    expect(shape(), want);
    mirrored();
  }

  testWidgets('from the Browser: edits and undo meanwhile, then it comes as its own step', (tester) async {
    await start(tester);
    final synth = rack.addSynthUndoable();
    await tester.pump();
    final gate = fake.padGate = Completer<void>();
    await fromBrowser(tester);
    expect(channels(), hasLength(1)); // nothing half-made shows
    rack.setVolume(synth, .3);
    rack.setVolume(synth, .4);
    await undoKey(tester);
    expect((channels().single.volume, history.depth), (.3, 2));
    await fromF8(tester); // another instrument meanwhile
    expect(history.depth, 3);
    gate.complete();
    await tester.pumpAndSettle();
    expect([for (final m in channels()) m.instrumentType], ['', kDrumPadsType, kDrumPadsType]);
    expect(samples(channels()[1].id), [null, null]);
    expect(samples(channels()[2].id), ['/k/a.wav', '/k/b.wav']);
    expect(history.depth, 4);
    mirrored();
    await undoKey(tester);
    await tester.pumpAndSettle();
    expect(channels(), hasLength(2));
    mirrored();
    await history.redo();
    await tester.pumpAndSettle();
    await thereAndBack(tester);
    await end(tester);
  });

  testWidgets('dropped on a channel that is deleted, or undone, while it loads: nothing is left over', (tester) async {
    await start(tester);
    for (final undone in [false, true]) {
      final id = rack.addSynthUndoable();
      c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
      await tester.pumpAndSettle();
      final gate = fake.padGate = Completer<void>();
      final g = await tester.startGesture(tester.getCenter(row), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(20, 0));
      await tester.pump();
      await g.moveTo(tester.getCenter(find.byKey(const Key('chName0'))));
      await tester.pump();
      await g.up();
      await tester.pump();
      undone ? await undoKey(tester) : rack.remove(id);
      gate.complete();
      await tester.pumpAndSettle();
      expect(channels(), isEmpty);
      mirrored();
    }
    await end(tester);
  });

  testWidgets('from the window menu of a channel added with F8: edits and undo meanwhile', (tester) async {
    await start(tester);
    await fromF8(tester);
    await tester.pumpAndSettle();
    final id = channels().single.id;
    c.read(windowManagerProvider.notifier).openInstrument(id, const Size(760, 500));
    await tester.pumpAndSettle();
    Future<void> menu() async {
      await tester.tap(find.byKey(const Key('instPresets')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('presetMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('presetMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preset-Kit')));
      await tester.pump();
    }

    final first = fake.padGate = Completer<void>();
    await menu();
    final second = fake.padGate = Completer<void>();
    first.complete();
    await tester.pump();
    await tester.pump();
    expect(samples(id), ['/k/a.wav', null]); // half-way
    rack.setPadInsert(id, 0, 5);
    rack.setVolume(id, .3);
    await undoKey(tester);
    second.complete();
    await tester.pumpAndSettle();
    expect(samples(id), ['/k/a.wav', '/k/b.wav']);
    expect(history.depth, 3); // added, pad insert, preset
    mirrored();
    await undoKey(tester);
    await tester.pumpAndSettle();
    expect((samples(id).nonNulls.length, rack.byId(id)!.pads[0].insert), (0, 5));
    mirrored();
    await history.redo();
    await tester.pumpAndSettle();

    // Asked for twice, and the instrument is replaced before the second one's turn.
    final gate = fake.padGate = Completer<void>();
    rack.clearPadLayer(id, 0, 0);
    await tester.pumpAndSettle();
    await menu();
    await menu();
    expect(rack.replaceInstrument(id, instrumentOfType(kKickType)), isTrue);
    gate.complete();
    await tester.pumpAndSettle();
    expect(channels().single.instrumentType, kKickType);
    mirrored();
    await undoKey(tester);
    await tester.pumpAndSettle();
    expect(samples(id), [null, '/k/b.wav']);
    await thereAndBack(tester);
    await end(tester);
  });
}
