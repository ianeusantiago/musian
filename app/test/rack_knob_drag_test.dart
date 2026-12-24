import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/channel_misc.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';
import 'package:musian/state/synth.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

Finder _k(String s) => find.byKey(Key(s));

/// A knob (or waveform marker) of a channel: how it is reached, its value.
typedef _Case = ({
  String name,
  String key,
  String? tab,
  bool synth,
  double Function(ChannelModel) of,
  double initial,

  /// The Kick that takes the channel's place has it too.
  bool stays,
});

_Case _sampler(String name, String key, String? tab, int n, {bool stays = false}) => (
      name: name,
      key: key,
      tab: tab,
      synth: false,
      of: (m) => m.samplerParams[n],
      initial: kSamplerDefaults[n],
      stays: stays,
    );

final _cases = <_Case>[
  (name: 'VOL', key: 'chVol0', tab: null, synth: false, of: (m) => m.volume, initial: kChannelDefaultVolume, stays: true),
  (name: 'PAN', key: 'chPan0', tab: null, synth: false, of: (m) => m.pan, initial: 0, stays: true),
  _sampler('PITCH', 'chPitch0', null, SmP.pitchCents, stays: true),
  _sampler('settings PITCH', 'csParam9', 'csTabSample', SmP.pitchCents, stays: true),
  _sampler('sample start', 'csParam${SmP.startOffset}', 'csTabSample', SmP.startOffset),
  _sampler('start marker', 'csMarker${SmP.startOffset}', 'csTabSample', SmP.startOffset),
  _sampler('voices (whole)', 'csParam${SmP.maxVoices}', 'csTabMisc', SmP.maxVoices),
  _sampler('INS attack', 'csParam${insEnv(1, InsP.attack)}', 'csTabIns', insEnv(1, InsP.attack)),
  (name: 'Misc', key: 'miscParam${MiP.levelPan}', tab: 'csTabMisc', synth: false, of: (m) => m.misc[MiP.levelPan],
    initial: kMiscDefaults[MiP.levelPan], stays: true),
  (name: 'synth', key: 'synthParam${SP.osc1Coarse}', tab: 'synthTabMain', synth: true,
    of: (m) => m.isSynth ? m.synthParams[SP.osc1Coarse] : double.nan, initial: kSynthDefaults[SP.osc1Coarse], stays: false),
  (name: 'synth Misc', key: 'miscParam${MiP.gate}', tab: 'synthTabMisc', synth: true, of: (m) => m.misc[MiP.gate],
    initial: kMiscDefaults[MiP.gate], stays: true),
];

/// Every knob of a channel: one undo step per gesture, however it ends.
void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late ChannelRack rack;
  late History history;
  late int id;

  Future<void> start(WidgetTester tester, _Case k) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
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
    id = k.synth ? rack.addSynth() : await rack.add('/k/kick.wav');
    await tester.pumpAndSettle();
    if (k.tab case final tab?) {
      final wm = c.read(windowManagerProvider.notifier);
      k.synth ? wm.openSynth(id) : wm.openChannelSettings(id);
      await tester.pumpAndSettle();
      await tester.tap(_k(tab));
      await tester.pumpAndSettle();
    }
  }

  ChannelModel ch() => rack.byId(rack.resolve(id))!;

  Future<void> settle(WidgetTester tester, Future<void> f) async {
    await f;
    await tester.pumpAndSettle();
  }

  for (final k in _cases) {
    final (name: name, key: key, tab: _, synth: synth, of: of, initial: initial, stays: stays) = k;
    final marker = key.startsWith('csMarker');
    Offset by(double d) => marker ? Offset(d, 0) : Offset(0, -d);

    group(name, () {
      double value() => of(ch());

      /// The button is down and the knob has moved up.
      Future<TestGesture> drag(WidgetTester tester) async {
        await tester.ensureVisible(_k(key));
        await tester.pumpAndSettle();
        final g = await tester.startGesture(tester.getCenter(_k(key)));
        await g.moveBy(by(20));
        await g.moveBy(by(10));
        await tester.pump();
        expect(value(), greaterThan(initial));
        return g;
      }

      Future<void> release(WidgetTester tester, TestGesture g) async {
        await g.moveBy(by(20));
        await g.up();
        await tester.pumpAndSettle();
      }

      testWidgets('a drag is one step', (tester) async {
        await start(tester, k);
        await release(tester, await drag(tester));
        expect(history.depth, 1);
        final reached = value();
        await settle(tester, history.undo());
        expect(value(), initial);
        await settle(tester, history.redo());
        expect(value(), reached);
      });

      testWidgets('undo and redo mid-drag take it back', (tester) async {
        await start(tester, k);
        rack.toggleMute(id);
        var g = await drag(tester);
        await settle(tester, history.undo());
        expect(value(), initial);
        expect(ch().mute, isFalse);
        await release(tester, g);
        expect(value(), initial);
        expect(c.read(historyProvider).canRedo, isTrue);
        g = await drag(tester);
        await settle(tester, history.redo());
        await release(tester, g);
        expect(value(), initial);
        expect(ch().mute, isTrue);
        expect(history.depth, 1);
      });

      testWidgets('channel deleted mid-drag: the drag is its own step', (tester) async {
        await start(tester, k);
        final g = await drag(tester);
        final reached = value();
        rack.remove(id);
        await tester.pumpAndSettle();
        await release(tester, g);
        expect(history.depth, 2);
        await settle(tester, history.undo());
        expect(value(), reached);
        await settle(tester, history.undo());
        expect(value(), initial);
      });

      testWidgets('channel replaced mid-drag: the drag is its own step', (tester) async {
        await start(tester, k);
        final g = await drag(tester);
        final reached = value();
        rack.replaceInstrument(id, kInstruments.first);
        await tester.pumpAndSettle();
        await release(tester, g);
        expect(ch().instrument, kInstruments.first);
        if (stays) expect(value(), reached);
        expect(history.depth, 2);
        await settle(tester, history.undo());
        expect(ch().isSynth, synth);
        expect(value(), reached);
        await settle(tester, history.undo());
        expect(value(), initial);
      });

      testWidgets('window closed mid-drag: one step, later moves do nothing', (tester) async {
        await start(tester, k);
        final g = await drag(tester);
        final reached = value();
        c.read(windowManagerProvider.notifier)
            .close(k.tab == null ? WindowKind.channelRack : (synth ? WindowKind.synth : WindowKind.channelSettings));
        await tester.pumpAndSettle();
        expect(history.depth, 1);
        await release(tester, g);
        expect(value(), reached);
        expect(history.depth, 1);
        await settle(tester, history.undo());
        expect(value(), initial);
      });

      testWidgets('project replaced mid-drag: nothing reaches the new one', (tester) async {
        await start(tester, k);
        final doc = captureDocument(c);
        final g = await drag(tester);
        rack.reset();
        history.reset();
        await rack.loadFrom(doc, doc.samples);
        id = c.read(channelRackProvider).single.id;
        await tester.pumpAndSettle();
        await release(tester, g);
        expect(value(), initial);
        expect(history.depth, 0);
      });

      if (marker) return; // no wheel, no double-click
      testWidgets('a wheel run is one step, a double-click another', (tester) async {
        await start(tester, k);
        await tester.ensureVisible(_k(key));
        await tester.pumpAndSettle();
        final m = TestPointer(9, PointerDeviceKind.mouse)..hover(tester.getCenter(_k(key)));
        for (var n = 0; n < 3; n++) {
          await tester.sendEventToBinding(m.scroll(const Offset(0, -20)));
          await tester.pump();
        }
        final reached = value();
        expect(reached, greaterThan(initial));
        expect(history.depth, 1);
        await tester.tap(_k(key));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(_k(key));
        await tester.pumpAndSettle();
        expect(value(), initial);
        expect(history.depth, 2);
        await settle(tester, history.undo());
        expect(value(), reached);
        await settle(tester, history.undo());
        expect(value(), initial);
      });
    });
  }

  testWidgets('settings window pointed at another channel mid-drag: the first keeps its step', (tester) async {
    await start(tester, _cases[3]);
    final other = await rack.add('/k/snare.wav');
    await tester.pumpAndSettle();
    await tester.ensureVisible(_k('csParam9'));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(_k('csParam9')));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -10));
    c.read(windowManagerProvider.notifier).openChannelSettings(other);
    await tester.pumpAndSettle();
    await g.moveBy(const Offset(0, -20));
    await g.up();
    await tester.pumpAndSettle();
    expect(rack.byId(other)!.samplerParams[SmP.pitchCents], 0);
    expect(ch().samplerParams[SmP.pitchCents], greaterThan(0));
    expect(history.depth, 1);
  });
}
