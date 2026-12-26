import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sampler_settings.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// What is dragged stays under the mouse, and what opens or drops does so
/// where the mouse is, at any scale of the interface.
void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  Finder k(String s) => find.byKey(Key(s));

  Future<void> pump(WidgetTester tester, double scale, {Size size = const Size(2160, 1500)}) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    c.read(settingsProvider.notifier).setUiScale(scale);
    await tester.pumpAndSettle();
  }

  /// Drags [f] by [by] window pixels and tells how far it went.
  Future<Offset> drag(WidgetTester tester, Finder f, Offset by) async {
    final from = tester.getCenter(f);
    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 4; i++) {
      await g.moveBy(by / 4);
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    return tester.getCenter(f) - from;
  }

  void near(Offset got, Offset want, {double by = 1.5}) {
    expect(got.dx, closeTo(want.dx, by));
    expect(got.dy, closeTo(want.dy, by));
  }

  for (final scale in [0.8, 1.0, 1.5]) {
    group('at ${(scale * 100).round()} %', () {
      testWidgets('points of the Mixer EQ', (tester) async {
        await pump(tester, scale);
        c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
        await tester.pumpAndSettle();
        near(await drag(tester, k('eqHandle1'), const Offset(-24, 12)), const Offset(-24, 12));
      });

      testWidgets('points of the EQ effect', (tester) async {
        await pump(tester, scale);
        c.read(mixerProvider.notifier).setFx(2, 0, 7);
        c.read(windowManagerProvider.notifier).openEffect(2, 0, size: fxType(7)!.windowSize);
        await tester.pumpAndSettle();
        near(await drag(tester, k('eqPoint3'), const Offset(40, -20)), const Offset(40, -20));
      });

      testWidgets('markers of a sample', (tester) async {
        await pump(tester, scale);
        final id = await c.read(channelRackProvider.notifier).add('/k/kick.wav');
        c.read(windowManagerProvider.notifier).openChannelSettings(id);
        await tester.pumpAndSettle();
        near(await drag(tester, k('csMarker${SmP.startOffset}'), const Offset(60, 0)), const Offset(60, 0));
      });

      testWidgets('windows and their corner', (tester) async {
        await pump(tester, scale);
        c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
        await tester.pumpAndSettle();
        final title = find.byKey(const Key('window-title'));
        near(await drag(tester, title, const Offset(60, 40)), const Offset(60, 40), by: 20); // the slop
        final a = await drag(tester, title, const Offset(100, 60));
        final b = await drag(tester, title, const Offset(200, 120));
        near(b - a, const Offset(100, 60));
        final s = await drag(tester, k('resize-channelRack'), const Offset(100, 60));
        final t = await drag(tester, k('resize-channelRack'), const Offset(200, 120));
        near(t - s, const Offset(100, 60));
      });

      testWidgets('a fader and a knob move as much for what is seen', (tester) async {
        await pump(tester, scale);
        c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
        await tester.pumpAndSettle();
        await drag(tester, k('mixPan1'), Offset(0, -20 * scale));
        final pan = c.read(mixerProvider)[1].pan;
        await tester.pumpWidget(const SizedBox());
        await pump(tester, 1);
        c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
        await tester.pumpAndSettle();
        await drag(tester, k('mixPan1'), const Offset(0, -20));
        expect(pan, closeTo(c.read(mixerProvider)[1].pan, 1e-6));
        expect(pan, isNot(0));
      });

      testWidgets('a clip goes where it is dropped, its menu opens at the mouse', (tester) async {
        await pump(tester, scale);
        final id = await c.read(projectProvider.notifier).addFileAt('/abc.wav', lane: 0, frame: 0);
        await tester.pumpAndSettle();
        final clip = find.byKey(ValueKey('clip$id'));
        final from = tester.getTopLeft(clip);
        final beat = 48.0 * scale; // enough to leave the first lane and beat
        await drag(tester, clip, Offset(beat * 4, 0));
        final info = c.read(projectProvider.notifier).clipById(id)!.info;
        expect(info.startFrame, greaterThan(0));
        expect(tester.getTopLeft(clip).dx - from.dx, closeTo(beat * 4, 30 * scale));
      });

      testWidgets('a menu opens where the right click was', (tester) async {
        await pump(tester, scale);
        c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
        await tester.pumpAndSettle();
        final at = tester.getCenter(k('mixName2'));
        await tester.tapAt(at, buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        final item = tester.getRect(find.byType(MenuItemButton).first);
        expect((item.left - at.dx).abs(), lessThan(40 * scale));
        expect(item.top - at.dy, inInclusiveRange(-1, 60 * scale));
      });

      testWidgets('a tooltip is beside what it explains', (tester) async {
        await pump(tester, scale);
        final tips = find.byType(Tooltip);
        if (tips.evaluate().isEmpty) return;
        final f = tips.first, at = tester.getRect(f);
        tester.state<TooltipState>(f).ensureTooltipVisible();
        await tester.pump(const Duration(seconds: 1));
        final text = find.text(tester.widget<Tooltip>(f).message!).last;
        expect((tester.getCenter(text).dy - at.center.dy).abs(), lessThan(90 * scale));
        await tester.pump(const Duration(seconds: 5));
      });
    });
  }
}
