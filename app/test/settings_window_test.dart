import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/audio_output.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/project_info.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/templates.dart';
import 'package:musian/theme/musian_palette.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/settings/settings_window.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'dart:io';

import 'fake_engine.dart';

class _Templates extends Templates {
  @override
  List<TemplateInfo> build() => const [TemplateInfo(name: 'Batida', path: 'C:/t/Batida.musian')];
}

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late List<String?> picks;

  Future<void> pump(WidgetTester tester, {Size size = const Size(1440, 900)}) async {
    fake = FakeEngine();
    picks = [];
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() async => Directory('C:/docs')),
      folderPickerProvider.overrideWithValue(() async => picks.removeAt(0)),
      templatesProvider.overrideWith(_Templates.new),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
  }

  Finder k(String s) => find.byKey(Key(s));
  bool isOpen() => c.read(windowManagerProvider).any((w) => w.kind == WindowKind.settings && !w.minimized);
  MusianSettings settings() => c.read(settingsProvider);

  Future<void> tab(WidgetTester tester, String id) async {
    openSettings(c.read(windowManagerProvider.notifier), c.read(settingsTabProvider.notifier), id);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(k(key));
    await tester.pumpAndSettle();
    await tester.tap(k(key));
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String key, String item) async {
    await tap(tester, key);
    await tester.tap(find.text(item).last);
    await tester.pumpAndSettle();
  }

  testWidgets('F10 opens and closes it, F11 goes to Projeto, Esc closes; shortcuts work after', (tester) async {
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pumpAndSettle();
    expect(isOpen(), isTrue);
    expect(k('set-tab-audio'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f11);
    await tester.pumpAndSettle();
    expect((isOpen(), c.read(settingsTabProvider)), (true, 'project'));
    expect(k('set-title'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(isOpen(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10); // the last tab, and the keyboard still works
    await tester.pumpAndSettle();
    expect((isOpen(), c.read(settingsTabProvider)), (true, 'project'));
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pumpAndSettle();
    expect(isOpen(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(c.read(projectProvider).isPlaying, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
  });

  testWidgets('the tabs come from one list', (tester) async {
    await pump(tester);
    expect([for (final t in settingsTabs) t.id], ['audio', 'midi', 'general', 'files', 'project']);
    for (final t in settingsTabs) {
      await tab(tester, t.id);
      expect(tester.takeException(), isNull);
      expect(k('set-tab-${t.id}'), findsOneWidget);
    }
  });

  testWidgets('keyboard: Tab reaches the controls, Space and arrows change them', (tester) async {
    await pump(tester);
    await tab(tester, 'general');
    Future<void> focusOn(String key) async {
      for (var i = 0; i < 60; i++) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx != null && find.descendant(of: k(key), matching: find.byElementPredicate((e) => e == ctx)).evaluate().isNotEmpty) return;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      fail('Tab never reached $key');
    }

    await focusOn('set-animations');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(settings().animations, isFalse);
    expect(c.read(projectProvider).isPlaying, isFalse); // Space stayed here
    await focusOn('set-undo');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(settings().undoLevels, greaterThan(200));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
    expect(c.read(settingsTabProvider), 'files');
  });

  group('Áudio', () {
    testWidgets('device, mode and buffer are used at once', (tester) async {
      await pump(tester);
      await tab(tester, 'audio');
      expect(find.text('Padrão do Windows'), findsOneWidget);
      await pick(tester, 'set-device', 'Placa USB');
      expect(fake.output.deviceId, 'out-2');
      expect(settings().outputName, 'Placa USB');
      await tap(tester, 'set-mode-lowLatency');
      expect(settings().output.mode, OutputMode.lowLatency);
      await pick(tester, 'set-buffer', '256  (5,3 ms)');
      expect(fake.output, const OutputChoice(deviceId: 'out-2', mode: OutputMode.lowLatency, bufferFrames: 256));
      expect(find.textContaining('15,3 ms'), findsOneWidget); // measured: (256 + 480) / 48
      await pick(tester, 'set-device', 'Padrão do Windows');
      expect(fake.output.deviceId, isNull);
    });

    testWidgets('a refusal says why and changes nothing', (tester) async {
      await pump(tester);
      fake.outputRefusals[('out-2', OutputMode.shared)] = OutputError.inUse;
      await tab(tester, 'audio');
      await pick(tester, 'set-device', 'Placa USB');
      expect(find.text(outputErrorText(OutputError.inUse)), findsOneWidget);
      expect(settings().output, const OutputChoice());
      expect(fake.output, const OutputChoice());
    });

    testWidgets('a mode the device does not have is off, with the reason', (tester) async {
      await pump(tester);
      fake.outputRefusals[(null, OutputMode.exclusive)] = OutputError.notAllowed;
      await tab(tester, 'audio');
      await tap(tester, 'set-mode-exclusive');
      expect(settings().output.mode, OutputMode.shared);
      expect(find.textContaining(outputErrorText(OutputError.notAllowed)), findsWidgets);
    });

    testWidgets('a buffer of another mode is not carried over', (tester) async {
      await pump(tester);
      await tab(tester, 'audio');
      await pick(tester, 'set-buffer', '2016  (42,0 ms)');
      expect(settings().output.bufferFrames, 2016);
      await tap(tester, 'set-mode-lowLatency');
      expect(settings().output, const OutputChoice(mode: OutputMode.lowLatency));
    });

    testWidgets('a chosen device that is not there is still shown', (tester) async {
      await pump(tester);
      c.read(settingsProvider.notifier).setOutput(const OutputChoice(deviceId: 'gone'), name: 'Interface X');
      await tab(tester, 'audio');
      expect(find.text('Interface X (desconectado)'), findsOneWidget);
    });

    testWidgets('the sample rate waits for the next start and says so', (tester) async {
      await pump(tester);
      await tab(tester, 'audio');
      expect(k('set-rate-later'), findsNothing);
      await tap(tester, 'set-rate-44100');
      expect(settings().sampleRate, 44100);
      expect(k('set-rate-later'), findsOneWidget);
      expect(c.read(projectProvider).sampleRate, 48000);
      await tap(tester, 'set-rate-48000');
      expect(k('set-rate-later'), findsNothing);
    });

    testWidgets('building never asks the driver', (tester) async {
      await pump(tester);
      await tab(tester, 'audio');
      final asked = fake.capsAsked;
      expect(asked, greaterThan(0));
      c.read(settingsProvider.notifier).setTheme(MusianThemeId.smoke);
      await tester.pumpAndSettle();
      expect(fake.capsAsked, asked);
    });

    testWidgets('right after Stop the choice waits for the take instead of failing', (tester) async {
      await pump(tester);
      await tab(tester, 'audio');
      fake.outputBusy = 3; // the pass is ending
      final done = c.read(audioOutputProvider.notifier).choose(const OutputChoice(deviceId: 'out-2'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await done, isTrue);
      expect(settings().output.deviceId, 'out-2');
    });
  });

  testWidgets('Geral: every value at once', (tester) async {
    await pump(tester);
    await tab(tester, 'general');
    await tap(tester, 'set-theme-smoke');
    expect(settings().themeId, MusianThemeId.smoke);
    await tap(tester, 'set-scale-up');
    await tap(tester, 'set-scale-up');
    expect(settings().uiScale, 1.1);
    await tap(tester, 'set-scale-reset');
    expect(settings().uiScale, 1.0);
    await tap(tester, 'set-hints');
    expect(settings().hints, isFalse);
    await tap(tester, 'set-start-last');
    expect(settings().startWith, StartWith.last);
    await tap(tester, 'set-start-template');
    expect((settings().startWith, settings().startTemplate), (StartWith.template, 'Batida'));
    await tap(tester, 'set-start-empty');
    expect(settings().startWith, StartWith.empty);
  });

  testWidgets('the scale changes the size of everything, and clicks still land', (tester) async {
    await pump(tester);
    final before = tester.getRect(find.text('Arquivo'));
    c.read(settingsProvider.notifier).setUiScale(1.25);
    await tester.pumpAndSettle();
    final after = tester.getRect(find.text('Arquivo'));
    expect(after.height, closeTo(before.height * 1.25, .01));
    expect(tester.takeException(), isNull);
    await tab(tester, 'general');
    await tap(tester, 'set-animations');
    expect(settings().animations, isFalse);
    await tester.tap(find.text('Arquivo')); // a menu opens under its title
    await tester.pumpAndSettle();
    final item = tester.getRect(find.text('Abrir…'));
    expect(item.left, lessThan(300));
    await tester.tap(find.text('Arquivo'));
    await tester.pumpAndSettle();
  });

  testWidgets('a small window at 150 % still works', (tester) async {
    await pump(tester, size: const Size(1000, 640));
    c.read(settingsProvider.notifier).setUiScale(1.5);
    await tester.pumpAndSettle();
    for (final t in settingsTabs) {
      await tab(tester, t.id);
      expect(tester.takeException(), isNull, reason: t.id);
    }
  });

  testWidgets('without animations windows come and go at once', (tester) async {
    await pump(tester);
    c.read(settingsProvider.notifier).setAnimations(false);
    await tester.pump();
    c.read(windowManagerProvider.notifier).open(WindowKind.settings);
    await tester.pump();
    await tester.pump();
    final o = tester.widget<Opacity>(find.ancestor(of: k('set-tab-audio'), matching: find.byType(Opacity)).last);
    expect(o.opacity, 1);
    c.read(windowManagerProvider.notifier).close(WindowKind.settings);
    await tester.pump();
    await tester.pump();
    expect(k('set-tab-audio'), findsNothing);
  });

  testWidgets('Arquivos: folders, packs and copies', (tester) async {
    await pump(tester);
    await tab(tester, 'files');
    expect(find.textContaining('Gravações'), findsWidgets);
    picks = ['D:/takes', null, 'D:/packs'];
    await tap(tester, 'set-folder-takes');
    expect(settings().takesFolder, 'D:/takes');
    expect(find.text('D:/takes'), findsOneWidget);
    await tap(tester, 'set-folder-takes'); // cancelled
    expect(settings().takesFolder, 'D:/takes');
    await tap(tester, 'set-folder-takes-default');
    expect(settings().takesFolder, isNull);
    await tap(tester, 'set-pack-add');
    expect(c.read(browserPacksProvider), ['D:/packs']);
    await tap(tester, 'set-pack-remove-0');
    expect(c.read(browserPacksProvider), isEmpty);
    await tap(tester, 'set-autosave');
    expect(settings().autosave, isFalse);
  });

  testWidgets('Projeto: typing is saved as it is typed, undo shows in the field', (tester) async {
    await pump(tester);
    await tab(tester, 'project');
    await tester.enterText(k('set-title'), 'Noite');
    await tester.pump();
    expect(c.read(projectInfoProvider).title, 'Noite');
    await tester.enterText(k('set-author'), 'Ana');
    await tester.pump();
    expect(c.read(historyProvider.notifier).depth, 2);
    await c.read(historyProvider.notifier).undo();
    await c.read(historyProvider.notifier).undo();
    await tester.pumpAndSettle();
    expect(find.text('Noite'), findsNothing);
    // Shortcuts of the shell do not fire while typing.
    await tester.tap(k('set-title'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    expect(c.read(projectProvider).songMode, isFalse);
    await tap(tester, 'set-pan-triangular');
    expect((c.read(projectInfoProvider).panLaw, fake.panLaw), (PanLaw.triangular, 1));
    await tester.enterText(k('set-bpm'), '93,5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(projectProvider).bpm, 93.5);
    await tester.enterText(k('set-bpm'), '9999');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(projectProvider).bpm, 93.5);
    expect(find.text('93.5'), findsWidgets);
    await pick(tester, 'set-sig-num', '3');
    expect(c.read(markersProvider.notifier).startSignature, (3, 4));
    await pick(tester, 'set-sig-den', '8');
    expect(c.read(markersProvider.notifier).startSignature, (3, 8));
    c.read(hintProvider.notifier).clear();
  });

  testWidgets('settings that cannot be read leave defaults and a working window', (tester) async {
    await pump(tester);
    c.read(appSettingsProvider.notifier)
      ..set(kGeneralSettings, 'scale', 'big')
      ..set(kAudioSettings, 'mode', 7);
    for (final t in settingsTabs) {
      await tab(tester, t.id);
      expect(tester.takeException(), isNull);
    }
  });
}
