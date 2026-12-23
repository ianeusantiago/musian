import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/audio_editor.dart' hide documentsRootProvider;
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/effects.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/automation/automation_window.dart';
import 'package:musian/ui/channel_rack/graph_editor.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

/// Every inline field: the keys that edit the project from the shell edit the
/// text instead.
void main() {
  late ProviderContainer c;

  /// One selected clip, one step to undo and one to redo.
  Future<void> start(WidgetTester tester) async {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    final p = c.read(projectProvider.notifier);
    final id = await p.addFileAt('/abc.wav', lane: 0, frame: 0);
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    rack.setVolume(ch, .3);
    await c.read(historyProvider.notifier).undo();
    c.read(playlistViewProvider.notifier).select({id});
    await tester.pump();
  }

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(k);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  /// The Channel Rack's own keys.
  Future<void> rackKeys(WidgetTester tester) async {
    await ctrl(tester, LogicalKeyboardKey.keyK);
    for (final k in [LogicalKeyboardKey.keyG, LogicalKeyboardKey.keyC, LogicalKeyboardKey.delete]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(k);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
    }
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  Future<void> menu(WidgetTester tester, Finder on, String item) async {
    await tester.tap(on, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, item).last);
    await tester.pumpAndSettle();
  }

  Future<void> doubleTap(WidgetTester tester, Finder on) async {
    await tester.tap(on);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(on);
    await tester.pumpAndSettle();
  }

  Future<void> window(WidgetTester tester, WindowKind k) async {
    c.read(windowManagerProvider.notifier).open(k);
    await tester.pumpAndSettle();
  }

  final fields = <String, Future<String> Function(WidgetTester)>{
    'channel': (t) async {
      await window(t, WindowKind.channelRack);
      await menu(t, find.byKey(const Key('chName0')), 'Renomear');
      return 'chNameField0';
    },
    'insert': (t) async {
      await window(t, WindowKind.mixer);
      await doubleTap(t, find.byKey(const Key('mixName1')));
      return 'mixNameField';
    },
    'effect slot': (t) async {
      c.read(mixerProvider.notifier).applyFxSlot(0, 0, FxSlot.fresh(3));
      await window(t, WindowKind.mixer);
      await menu(t, find.byKey(const Key('fxSlot0')), 'Renomear');
      return 'fxNameField0';
    },
    'track': (t) async {
      await doubleTap(t, find.byKey(const Key('trackName0')));
      return 'trackNameField0';
    },
    'marker': (t) async {
      final m = c.read(markersProvider.notifier);
      m.applyAll([const Marker(id: 1, tick: 0, name: 'Refrão')]);
      await t.pump();
      await menu(t, find.text('Refrão'), 'Renomear');
      return 'markerNameField';
    },
    'pattern': (t) async {
      c.read(patternRenameRequestProvider.notifier).request();
      await t.pumpAndSettle();
      return 'patternNameField';
    },
    'BPM': (t) async {
      await doubleTap(t, find.byKey(const Key('bpm')));
      return 'bpmField';
    },
    'audio editor gain': (t) async {
      expect(await c.read(audioEditorProvider.notifier).openClip(c.read(projectProvider.notifier).allClips.first.info.id), isTrue);
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('ae-gain-field')), '12');
      await t.pump();
      return 'ae-gain-field';
    },
    'automation value': (t) async {
      c.read(automationsProvider.notifier).createClip(const AutoTarget(kAutoTempo), 'Tempo', .5);
      c.read(windowManagerProvider.notifier).openAutomation(c.read(automationsProvider).single.id);
      await t.pumpAndSettle();
      final area = t.getRect(find.byType(AutomationWindowBody));
      await t.tapAt(area.centerLeft + const Offset(10, 0), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(MenuItemButton, 'Digitar valor…'));
      await t.pumpAndSettle();
      return 'autoValueField';
    },
    'Browser search': (t) async {
      await t.tap(find.byKey(const Key('browserSearch')));
      await t.enterText(find.byKey(const Key('browserSearch')), 'xyz');
      await t.pump();
      return 'browserSearch';
    },
  };

  for (final MapEntry(key: name, value: open) in fields.entries) {
    testWidgets('$name: Delete, Ctrl+Z, Ctrl+Y and Ctrl+B stay in the field', (tester) async {
      await start(tester);
      final key = await open(tester);
      final field = find.byKey(Key(key));
      expect(field, findsOneWidget);
      final edit = tester.state<EditableTextState>(
          find.descendant(of: field, matching: find.byType(EditableText), matchRoot: true));
      final before = edit.textEditingValue.text;
      expect(before.length, greaterThan(1));
      edit.userUpdateTextEditingValue(
          edit.textEditingValue.copyWith(selection: const TextSelection.collapsed(offset: 0)),
          SelectionChangedCause.keyboard);
      await tester.pump();
      final depth = c.read(historyProvider.notifier).depth;
      final labels = c.read(historyProvider.notifier).labels.length;
      final clips = c.read(projectProvider.notifier).allClips.length;

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(edit.textEditingValue.text, before.substring(1), reason: 'Delete edits the text');
      await ctrl(tester, LogicalKeyboardKey.keyB);
      await ctrl(tester, LogicalKeyboardKey.keyZ);
      await ctrl(tester, LogicalKeyboardKey.keyY);
      expect(c.read(projectProvider.notifier).allClips, hasLength(clips));
      expect(c.read(historyProvider.notifier).depth, depth);
      expect(c.read(historyProvider.notifier).labels, hasLength(labels));
      await rackKeys(tester);
      expect(c.read(channelRackProvider), hasLength(1));
      expect(c.read(graphEditorProvider).open, isFalse);
      expect(c.read(historyProvider.notifier).labels, hasLength(labels));
      expect(field, findsOneWidget, reason: 'still typing');
      await end(tester);
    });
  }

  testWidgets('the rack keys work with the rack focused', (tester) async {
    await start(tester);
    await window(tester, WindowKind.channelRack);
    await tester.tapAt(tester.getBottomLeft(find.byKey(const Key('channelRack'))) + const Offset(200, -4));
    await tester.pump();
    await rackKeys(tester);
    expect(c.read(graphEditorProvider).open, isTrue);
    expect(c.read(historyProvider.notifier).labels, containsAll(['Clone channels', 'Delete channels']));
    await end(tester);
  });

  testWidgets('a Browser row focused: the Playlist keeps its clips, undo works', (tester) async {
    await start(tester);
    await tester.tap(find.descendant(of: find.byKey(const Key('browserTree')), matching: find.text('Plugins')));
    await tester.pump();
    final depth = c.read(historyProvider.notifier).depth;
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await ctrl(tester, LogicalKeyboardKey.keyB);
    expect(c.read(projectProvider.notifier).allClips, hasLength(1));
    expect(c.read(historyProvider.notifier).depth, depth);
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.read(historyProvider.notifier).depth, depth - 1);
    await ctrl(tester, LogicalKeyboardKey.keyY);
    expect(c.read(historyProvider.notifier).depth, depth);
    await end(tester);
  });

  testWidgets('without a field they work as before', (tester) async {
    await start(tester);
    final h = c.read(historyProvider.notifier);
    final depth = h.depth;
    await ctrl(tester, LogicalKeyboardKey.keyY);
    expect(h.depth, depth + 1);
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(h.depth, depth);
    await ctrl(tester, LogicalKeyboardKey.keyB);
    expect(c.read(projectProvider.notifier).allClips, hasLength(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(c.read(projectProvider.notifier).allClips, hasLength(1));
    await end(tester);
  });
}
