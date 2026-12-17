import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/ui/timeline_screen.dart';

import 'fake_engine.dart';

const _bannerText = 'Áudio indisponível — toque para tentar novamente';

void main() {
  group('LoadGate', () {
    test('drains immediately when idle', () {
      var destroyed = 0;
      final g = LoadGate()..close(() => destroyed++);
      expect(destroyed, 1);
      expect(g.closed, isTrue);
    });

    test('defers teardown until in-flight load finishes', () async {
      var destroyed = 0;
      final g = LoadGate();
      final done = Completer<int>();
      final load = g.run(() => done.future);
      g.close(() => destroyed++);
      expect(destroyed, 0, reason: 'must not destroy while a load runs');
      expect(() => g.run(() async => 1), throwsStateError);
      done.complete(7);
      expect(await load, 7);
      expect(destroyed, 1);
      g.close(() => destroyed++);
      expect(destroyed, 1);
    });

    test('drains after a failing load', () async {
      var destroyed = 0;
      final g = LoadGate();
      final done = Completer<int>();
      final load = g.run(() => done.future);
      g.close(() => destroyed++);
      done.completeError(MusianLoadException(-3, 'x'));
      await expectLater(load, throwsA(isA<MusianLoadException>()));
      expect(destroyed, 1);
    });
  });

  testWidgets('engineErrorScreenShowsMessage', (tester) async {
    await tester.pumpWidget(const EngineErrorApp(detail: 'Invalid argument(s): libmusian_engine.so'));
    expect(find.text('Não foi possível iniciar o motor de áudio'), findsOneWidget);
    expect(find.textContaining('libmusian_engine.so'), findsOneWidget);
  });

  Widget app(ProviderContainer c) => UncontrolledProviderScope(
        container: c,
        child: MaterialApp(theme: musianTheme(MusianThemeId.labWhite), home: const TimelineScreen()),
      );

  testWidgets('noBannerWhenDeviceOk', (tester) async {
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(FakeEngine())]);
    addTearDown(c.dispose);
    await tester.pumpWidget(app(c));
    expect(find.text(_bannerText), findsNothing);
  });

  testWidgets('deviceFailureShowsBannerAndTapRetries', (tester) async {
    final fake = FakeEngine()
      ..deviceOn = false
      ..deviceFails = true;
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    await tester.pumpWidget(app(c));
    expect(find.text(_bannerText), findsOneWidget);
    await tester.tap(find.text(_bannerText));
    await tester.pump();
    expect(fake.startAttempts, 1);
    expect(find.text(_bannerText), findsOneWidget, reason: 'still failing');
    fake.deviceFails = false;
    await tester.tap(find.text(_bannerText));
    await tester.pump();
    expect(fake.startAttempts, 2);
    expect(find.text(_bannerText), findsNothing);
  });

  testWidgets('failedResumeShowsBanner', (tester) async {
    final fake = FakeEngine();
    final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
    addTearDown(c.dispose);
    await tester.pumpWidget(app(c));
    c.read(projectProvider.notifier).onPaused();
    fake.deviceFails = true;
    c.read(projectProvider.notifier).onResumed();
    await tester.pump();
    expect(find.text(_bannerText), findsOneWidget);
  });
}
