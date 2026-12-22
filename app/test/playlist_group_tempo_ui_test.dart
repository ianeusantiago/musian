import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/track_commands.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/automation/automation_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

ProviderContainer _container() {
  final c = ProviderContainer(overrides: [
    engineProvider.overrideWithValue(FakeEngine()),
    windowTitleProvider.overrideWithValue((_) {}),
  ]);
  addTearDown(c.dispose);
  return c;
}

Finder _k(String k) => find.byKey(Key(k));

void main() {
  Future<void> pump(WidgetTester tester, ProviderContainer c) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
  }

  group('grouping several tracks', () {
    List<int> groups(ProviderContainer c) => [for (final t in c.read(projectProvider).tracks) t.group];
    List<int> ids(ProviderContainer c) => [for (final t in c.read(projectProvider).tracks) t.id];
    Future<void> click(WidgetTester t, int i, [LogicalKeyboardKey? mod]) async {
      if (mod != null) await t.sendKeyDownEvent(mod);
      await t.tap(_k('trackName$i'), kind: PointerDeviceKind.mouse);
      if (mod != null) await t.sendKeyUpEvent(mod);
      await t.pump(const Duration(milliseconds: 400)); // no double tap
    }

    Future<void> shiftG(WidgetTester t) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyG);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
    }

    testWidgets('Ctrl / Shift+click select, Shift+G groups, one undo', (tester) async {
      final c = _container();
      c.read(projectProvider.notifier).ensureTrack(4);
      await pump(tester, c);
      final t = ids(c);
      Set<int> sel() => c.read(playlistViewProvider).trackSelection;
      await click(tester, 0);
      expect(sel(), {t[0]});
      await click(tester, 2, LogicalKeyboardKey.controlLeft);
      expect(sel(), {t[0], t[2]});
      await click(tester, 2, LogicalKeyboardKey.controlLeft);
      expect(sel(), {t[0]});
      await click(tester, 1);
      await click(tester, 3, LogicalKeyboardKey.shiftLeft);
      expect(sel(), {t[1], t[2], t[3]});
      final depth = c.read(historyProvider.notifier).depth;
      await shiftG(tester);
      expect(groups(c), [0, 0, t[1], t[1], 0]);
      expect(c.read(historyProvider.notifier).depth, depth + 1);
      await c.read(historyProvider.notifier).undo();
      expect(groups(c), [0, 0, 0, 0, 0]);
      await tester.pump();
      await tester.tap(_k('trackName2'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(sel(), {t[1], t[2], t[3]}); // right-click inside keeps the selection
      await tester.tap(_k('trackMenuGroupSelected'));
      await tester.pumpAndSettle();
      expect(groups(c), [0, 0, t[1], t[1], 0]);
      expect(c.read(historyProvider.notifier).depth, depth + 1);
    });

    testWidgets('one track: Shift+G groups with the one above; none: a hint', (tester) async {
      final c = _container();
      c.read(projectProvider.notifier).ensureTrack(1);
      await pump(tester, c);
      await click(tester, 1);
      await shiftG(tester);
      expect(groups(c), [0, ids(c)[0]]);
      c.read(playlistViewProvider.notifier).clearTracks();
      await tester.pumpAndSettle();
      await shiftG(tester);
      expect(c.read(hintProvider), contains('Selecione pistas'));
    });

    test('no nested groups: a selected parent brings its tracks; New clears', () {
      final c = _container();
      final ps = c.read(projectProvider.notifier)..ensureTrack(3);
      final t = ids(c), h = c.read(historyProvider.notifier);
      h.run(SetTrackPropsCommand(t[3], 'Group', group: t[2]));
      expect(h.run(groupTracks(c.read(projectProvider), {t[0], t[2]})!), isTrue);
      expect(groups(c), [0, 0, t[0], t[0]]);
      expect(groupTracks(c.read(projectProvider), {t[0], t[2]}), isNull);
      c.read(playlistViewProvider.notifier).selectTracks({t[0]});
      ps.reset();
      expect(c.read(playlistViewProvider).trackSelection, isEmpty);
    });
  });

  group('I6 tempo points in BPM', () {
    Future<(ProviderContainer, int)> editor(WidgetTester tester, AutoTarget target, double v) async {
      final c = _container();
      final autos = c.read(automationsProvider.notifier);
      final id = autos.createClip(target, 'A', v)!;
      c.read(windowManagerProvider.notifier).openAutomation(id);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: musianTheme(MusianThemeId.labWhite),
          home: const Scaffold(
            body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 620, height: 220, child: AutomationWindowBody())),
          ),
        ),
      ));
      await tester.pump();
      return (c, id);
    }

    double y(double v) => 10 + (1 - v) * 200;

    testWidgets('typed, shown while dragging and hovering, and on the axis', (tester) async {
      final (c, id) = await editor(tester, const AutoTarget(kAutoTempo), tempoNorm(140));
      List<AutoPoint> pts() => c.read(automationsProvider).firstWhere((a) => a.id == id).points;
      for (final b in ['10', '138', '266', '394', '522']) {
        expect(find.text(b), findsOneWidget);
      }
      final at = tester.getTopLeft(find.byType(AutomationWindowBody)) + Offset(10, y(tempoNorm(140)));
      await tester.tapAt(at, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Digitar valor…'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_k('autoValueField')).controller!.text, '140');
      expect(find.text('BPM'), findsOneWidget);
      await tester.enterText(_k('autoValueField'), '174,5');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(tempoOf(pts().first.v), closeTo(174.5, 1e-9));
      final from = at.translate(0, y(tempoNorm(174.5)) - y(tempoNorm(140)));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(from);
      await tester.pump();
      expect(find.text('174.5 BPM'), findsOneWidget);
      await mouse.down(from);
      await mouse.moveTo(from - const Offset(0, 3));
      await mouse.moveTo(from - const Offset(0, 5));
      await mouse.moveTo(tester.getTopLeft(find.byType(AutomationWindowBody)) + Offset(10, y(.5)));
      await tester.pump();
      expect(find.text('266 BPM'), findsOneWidget);
      await mouse.up();
      await mouse.removePointer();
      await tester.pump();
      expect(tempoOf(pts().first.v), closeTo(266, 1e-6));
      await tester.pump(const Duration(seconds: 1)); // double-tap timer
    });

    testWidgets('typed BPM out of range clamps to 10–522', (tester) async {
      final (c, id) = await editor(tester, const AutoTarget(kAutoTempo), tempoNorm(140));
      final o = tester.getTopLeft(find.byType(AutomationWindowBody));
      await tester.tapAt(o + Offset(10, y(tempoNorm(140))), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Digitar valor…'));
      await tester.pumpAndSettle();
      await tester.enterText(_k('autoValueField'), '900');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(tempoOf(c.read(automationsProvider).firstWhere((a) => a.id == id).points.first.v), 522);
    });
  });
}
