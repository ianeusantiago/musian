import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/browser_drag.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/preset_store.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/instruments/kick_window.dart';
import 'package:musian/ui/instruments/instrument_window.dart';
import 'package:musian/ui/piano_roll/keyboard.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';
import 'mem_preset_store.dart';

Finder _k(String s) => find.byKey(Key(s));

void main() {
  late FakeEngine fake;
  late MemPresetStore store;
  late ProviderContainer c;
  late ChannelRack rack;
  late History history;

  Future<void> start(WidgetTester tester) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      presetStoreProvider.overrideWithValue(store = MemPresetStore()),
      audioPickerProvider.overrideWithValue(() async => '/k/kick.wav'),
    ]);
    addTearDown(c.dispose);
    rack = c.read(channelRackProvider.notifier);
    history = c.read(historyProvider.notifier);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();
  }

  /// A channel of [type] with its window open, by double-click; its id.
  Future<int> open(WidgetTester tester, String type) async {
    await start(tester);
    final id = instrumentOfType(type)!.add(rack);
    await tester.pumpAndSettle();
    await tester.tap(_k('chName0'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(_k('chName0'));
    await tester.pumpAndSettle();
    expect(c.read(windowManagerProvider).last.kind, WindowKind.instrument);
    return id;
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  double param(int id, int n) => rack.knobValue(id, ChannelParam.instrument(n))!;

  testWidgets('"+" lists the instruments and adds one as one step', (tester) async {
    await start(tester);
    await tap(tester, _k('addChannel'));
    await tester.tap(find.text('Drum Pads').last);
    await tester.pumpAndSettle();
    expect(c.read(channelRackProvider).single.instrumentType, 'drumpads');
    expect(history.depth, 1);
    expect(_k('chInstIcon0'), findsOneWidget);
    expect(_k('chPitch0'), findsOneWidget);
  });

  testWidgets('kick: a knob drag is one step and moves the curve', (tester) async {
    final id = await open(tester, 'kick');
    KickCurvePainter curve() => tester.widget<CustomPaint>(_k('kickCurve')).painter as KickCurvePainter;
    final before = curve();
    final g = await tester.startGesture(tester.getCenter(_k('instParam0')));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(curve().shouldRepaint(before), isTrue);
    expect(curve().params[0], param(id, 0));
    await g.up();
    await tester.pumpAndSettle();
    expect(history.depth, 2);
    expect(param(id, 0), greaterThan(.4));
  });

  testWidgets('closing the window mid-drag keeps one step; a late move does nothing', (tester) async {
    final id = await open(tester, 'kick');
    final g = await tester.startGesture(tester.getCenter(_k('instParam0')));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -20));
    c.read(windowManagerProvider.notifier).close(WindowKind.instrument);
    await tester.pumpAndSettle();
    final v = param(id, 0);
    await g.moveBy(const Offset(0, -40));
    await g.up();
    await tester.pumpAndSettle();
    expect(param(id, 0), v);
    expect(history.depth, 2);
    await history.undo();
    expect(param(id, 0), kKickParams[0].defaultValue);
    await tester.pumpAndSettle();
  });

  testWidgets('wheel notches are one step, presets another', (tester) async {
    final id = await open(tester, 'kick');
    final at = tester.getCenter(_k('instParam3'));
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -20)));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -20)));
    await tester.pumpAndSettle();
    expect(param(id, 3), greaterThan(.5));
    expect(history.depth, 2);
    await tap(tester, _k('instPresets'));
    await tester.tap(find.text('Pista').last);
    await tester.pumpAndSettle();
    expect(history.depth, 3);
    expect(rack.byId(id)!.instrumentParams, kKickPresets['Pista']!.params.values);
  });

  testWidgets('Tri Osc: wave pictures, switches; settings have INS and Misc only', (tester) async {
    final id = await open(tester, 'triosc');
    await tap(tester, _k('instChoice9_2'));
    expect(param(id, 9), closeTo(.4, 1e-9));
    await tap(tester, _k('instChoice9_0'));
    expect(param(id, 9), 0);
    await tap(tester, _k('instSwitch28'));
    expect(param(id, 28), 1);
    await tap(tester, _k('instSettings'));
    expect(_k('csTabSample'), findsNothing);
    expect(_k('insTarget1'), findsOneWidget);
    await tap(tester, _k('csTabMisc'));
    expect(_k('csParam9'), findsOneWidget);
  });

  testWidgets('kick settings: Misc only', (tester) async {
    await open(tester, 'kick');
    await tap(tester, _k('instSettings'));
    expect(_k('csTabIns'), findsNothing);
    expect(_k('csParam9'), findsOneWidget);
  });

  testWidgets('Drum Pads: height is the velocity, the click selects the pad', (tester) async {
    final id = await open(tester, 'drumpads');
    final r = tester.getRect(_k('pad5'));
    await tester.tapAt(r.topCenter + const Offset(0, 2));
    await tester.tapAt(r.bottomCenter - const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(fake.padPreviews.map((x) => (x.$1, x.$2)), [(id, 5), (id, 5)]);
    expect(fake.padPreviews[0].$3, greaterThan(.9));
    expect(fake.padPreviews[1].$3, lessThan(.1));
    expect(history.depth, 1);
    expect(_k('instParam${5 * 9 + PadP.volume}'), findsOneWidget);
    // Pad 1 is bottom left.
    expect(tester.getCenter(_k('pad0')).dy, greaterThan(tester.getCenter(_k('pad15')).dy));
  });

  for (final (type, button) in [
    (kKickType, 'instPresets'),
    (kTriOscType, 'instPresets'),
    (kDrumPadsType, 'instPresets'),
    ('synth', 'synthPresets'),
  ]) {
    testWidgets('$type: own presets are saved, stepped through, loaded and deleted', (tester) async {
      final int id;
      if (type == 'synth') {
        await start(tester);
        id = rack.addSynth();
        c.read(windowManagerProvider.notifier).openSynth(id);
        await tester.pumpAndSettle();
      } else {
        id = await open(tester, type);
      }
      final knob = type == 'synth'
          ? const ChannelParam.synth(1)
          : ChannelParam.instrument(type == kDrumPadsType ? PadP.output : 1);
      double now() => rack.knobValue(id, knob)!;
      Future<void> menu() async {
        await tap(tester, _k(button));
        await tap(tester, _k('presetMenu'));
      }

      Future<void> save(String name) async {
        await menu();
        await tester.tap(_k('presetSave'));
        await tester.pumpAndSettle();
        await tester.enterText(_k('promptField'), name);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      rack.nudgeKnob(id, knob, .111);
      await save('Zz A');
      rack.nudgeKnob(id, knob, .222);
      await save('Zz B');
      expect(store.files, hasLength(2));
      expect(store.files.values.every((x) => x.type == type && x.kind == PresetKind.instrument), isTrue);

      // The factory ones first, then these; round at the ends.
      final d = history.depth;
      await tap(tester, _k('instPresetPrev'));
      expect((now(), history.depth), (.111, d + 1));
      await tap(tester, _k('instPresetNext'));
      expect((now(), c.read(hintProvider)), (.222, 'Preset: Zz B'));
      await tap(tester, _k('instPresetNext'));
      expect(c.read(hintProvider), 'Preset: ${type == 'synth' ? 'Init' : instrumentOfType(type)!.presets.keys.first}');
      await tap(tester, _k('instPresetPrev'));
      expect(now(), .222);

      await menu();
      await tester.tap(_k('preset-Zz A'));
      await tester.pumpAndSettle();
      expect(now(), .111);
      await menu();
      await tap(tester, _k('presetDelete'));
      await tester.tap(_k('presetDelete-Zz A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apagar').last);
      await tester.pumpAndSettle();
      expect(store.files.values.single.name, 'Zz B');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Drum Pads: drop, pick, range, split, insert, source', (tester) async {
    final id = await open(tester, 'drumpads');
    PadModel pad(int i) => rack.byId(id)!.pads[i];
    tester
        .widget<DragTarget<BrowserDrag>>(find.ancestor(of: _k('pad2'), matching: find.byType(DragTarget<BrowserDrag>)).first)
        .onAcceptWithDetails!(DragTargetDetails(data: const SampleDrag('/k/clap.wav'), offset: Offset.zero));
    await tester.pumpAndSettle();
    expect(pad(2).first!.path, '/k/clap.wav');
    expect(tester.widget<Text>(_k('padName2')).data, 'clap');
    expect(history.depth, 2);
    await tap(tester, _k('padLayer1'));
    expect(pad(2).layers[1]!.path, '/k/kick.wav');
    await tap(tester, _k('padSplit'));
    expect(pad(2).layers[1]!.lo, .5);
    final d = history.depth;
    await tester.ensureVisible(_k('padRange0'));
    final r = tester.getRect(_k('padRange0'));
    var g = await tester.startGesture(r.center);
    await g.moveBy(const Offset(10, 0));
    await g.moveBy(const Offset(11, 0));
    await g.up();
    await tester.pumpAndSettle();
    expect(pad(2).layers[0]!.hi, closeTo(.75, .02));
    expect(history.depth, d + 1);
    // Interrupted by the window closing: still one step.
    g = await tester.startGesture(tester.getRect(_k('padRange0')).centerLeft + const Offset(2, 0));
    await g.moveBy(const Offset(20, 0));
    c.read(windowManagerProvider.notifier).close(WindowKind.instrument);
    await tester.pumpAndSettle();
    await g.up();
    expect(pad(2).layers[0]!.lo, closeTo(.26, .02));
    expect(history.depth, d + 2);
  });

  testWidgets('arrows go past a kit whose sample is missing', (tester) async {
    final id = await open(tester, 'drumpads');
    fake.failNames.add('sumiu.wav');
    for (final (n, s) in [('A', 'sumiu.wav'), ('B', 'tem.wav')]) {
      await store.save(PresetKind.instrument, kDrumPadsType, n, {
        'params': instrumentOfType(kDrumPadsType)!.defaults,
        'pads': [
          {'pad': 0, 'layers': [{'layer': 0, 'sample': '/k/$s'}]},
        ],
      });
    }
    final last = instrumentOfType(kDrumPadsType)!.presets.keys.last;
    await rack.applyInstrumentPreset(id, last);
    await tester.pumpAndSettle();
    await tap(tester, _k('instPresetNext'));
    expect(c.read(hintProvider), 'Não foi possível usar este preset');
    await tap(tester, _k('instPresetNext'));
    expect(c.read(hintProvider), 'Preset: B');
    expect(rack.byId(id)!.pads[0].first!.path, '/k/tem.wav');
    await tap(tester, _k('instPresetPrev')); // A again
    await tap(tester, _k('instPresetPrev'));
    expect(c.read(hintProvider), 'Preset: $last');
  });

  testWidgets('a kit whose samples cannot be copied is not saved, and says so', (tester) async {
    await open(tester, 'drumpads');
    store.refuseSamples = true;
    await tap(tester, _k('instPresets'));
    await tester.ensureVisible(_k('presetMenu'));
    await tester.pumpAndSettle();
    await tap(tester, _k('presetMenu'));
    await tester.tap(_k('presetSave'));
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(hintProvider), 'Não foi possível copiar os samples: o preset não foi salvo');
  });

  testWidgets('Drum Pads: piece and mixer insert menus', (tester) async {
    final id = await open(tester, 'drumpads');
    await tap(tester, _k('padSource'));
    await tester.tap(find.widgetWithText(MenuItemButton, 'Cowbell'));
    await tester.pumpAndSettle();
    expect(padName(rack.byId(id)!, 0), 'Cowbell');
    await tap(tester, _k('padInsert'));
    await tester.tap(find.widgetWithText(MenuItemButton, 'Master'));
    await tester.pumpAndSettle();
    expect(fake.padInserts[(id, 0)], 0);
    expect(history.depth, 3);
  });

  testWidgets('everything of the pad editor fits the default window', (tester) async {
    final id = await open(tester, 'drumpads');
    await rack.loadPadSample(id, 0, '/k/a.wav');
    await rack.loadPadSample(id, 0, '/k/b.wav', layer: 1);
    await tester.pumpAndSettle();
    final body = tester.getRect(find.byType(InstrumentWindowBody));
    expect(tester.getRect(_k('instValue${PadP.output}')).bottom, lessThan(body.bottom));
  });

  testWidgets('a file that does not open says so', (tester) async {
    await open(tester, 'drumpads');
    fake.failNames.add('kick.wav');
    await tap(tester, _k('padLayer0'));
    expect(c.read(hintProvider), 'Não foi possível abrir este arquivo');
    expect(history.depth, 1);
  });

  testWidgets('replace from the window opens the new one', (tester) async {
    final id = await open(tester, 'kick');
    await tap(tester, _k('instReplace'));
    await tester.tap(find.widgetWithText(MenuItemButton, 'Tri Osc'));
    await tester.pumpAndSettle();
    expect(rack.byId(rack.resolve(id))!.instrumentType, 'triosc');
    expect(_k('instChoice0_0'), findsOneWidget);
    await history.undo();
    await tester.pumpAndSettle();
    expect(find.byType(KickView), findsNothing);
    expect(rack.byId(rack.resolve(id))!.instrumentType, 'kick');
  });

  testWidgets('the Piano Roll keys show the pad names', (tester) async {
    await open(tester, 'drumpads');
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await tester.pumpAndSettle();
    expect(tester.widget<PianoKeyboard>(find.byType(PianoKeyboard)).names[72], 'Bumbo');
  });

  testWidgets('an unknown instrument shows as such and opens nothing', (tester) async {
    await start(tester);
    await rack.loadFrom(
        ProjectDocument.fromJson({
          'format': 'musian', 'version': 2, 'bpm': 120, 'tracks': [],
          'channels': [{'id': 1, 'name': 'Futuro', 'kind': 'instrument', 'instrument': 'future'}],
        }),
        const {});
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(_k('chInstIcon0')).data, '?');
    await tester.tap(_k('chName0'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Trocar instrumento'), findsOneWidget);
    expect(find.text('Configurações do canal'), findsNothing);
    expect(find.byType(InstrumentWindowBody), findsNothing);
  });
}
