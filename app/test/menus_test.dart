import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/project/document.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/audio_editor.dart' show audioEditorProvider;
import 'package:musian/state/automation.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/channel_groups.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/edit_commands.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/last_touched.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/shortcuts.dart';
import 'package:musian/state/step_edit.dart';
import 'package:musian/state/track_commands.dart';
import 'package:musian/state/typing_piano.dart';
import 'package:musian/state/visuals.dart' show scenesProvider;
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/browser/browser_tree.dart' show openFolderProvider, revealFileProvider;
import 'package:musian/ui/controls/typing.dart';
import 'package:musian/ui/shell/menu_bar.dart';
import 'package:musian/ui/shell/shell_panel.dart';
import 'package:musian/ui/settings/settings_window.dart';
import 'package:musian/ui/windows/window_manager.dart';
import 'package:musian/ui/browser/browser_panel.dart';
import 'package:musian/ui/piano_roll/tool_dialogs.dart';
import 'package:musian/ui/channel_rack/graph_editor.dart';
import 'package:musian/state/markers.dart';
import 'package:musian/state/mixer_view.dart';
import 'package:musian/ui/browser/plugin_picker.dart';
import 'package:musian/version.dart';

import 'fake_engine.dart';

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late List<String> opened, asked;
  final cache = Directory.systemTemp.createTempSync('musian_menus_cache');
  tearDownAll(() => cache.deleteSync(recursive: true));

  Future<void> pump(WidgetTester tester) async {
    fake = FakeEngine();
    opened = [];
    asked = [];
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async {
        asked.add('audio');
        return '/k/kick.wav';
      }),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() async => Directory('C:/dados')),
      projectCacheRootProvider.overrideWithValue(() async => cache),
      projectOpenPickerProvider.overrideWithValue(() async {
        asked.add('open');
        return null;
      }),
      projectSavePickerProvider.overrideWithValue((_) async {
        asked.add('save');
        return null;
      }),
      openFolderProvider.overrideWithValue(opened.add),
      revealFileProvider.overrideWithValue(opened.add),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
  }

  Finder title(String s) => find.descendant(of: find.byType(ShellMenuBar), matching: find.text(s)).first;
  Finder item(String s) => find.ancestor(of: find.text(s), matching: find.byType(MenuItemButton)).last;

  Future<void> open(WidgetTester tester, String menu) async {
    await tester.tap(title(menu));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String menu, String entry) async {
    await open(tester, menu);
    await tester.tap(item(entry));
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String s) => tester.widget<MenuItemButton>(item(s)).onPressed != null;
  MenuSerializableShortcut? keysOf(WidgetTester tester, String s) => tester.widget<MenuItemButton>(item(s)).shortcut;

  /// Moves the mouse over [f] and tells what the hint says.
  Future<String?> hintOver(WidgetTester tester, Finder f) async {
    c.read(hintProvider.notifier).clear();
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset.zero);
    await g.moveTo(tester.getCenter(f));
    await tester.pump();
    final h = c.read(hintProvider);
    await g.removePointer();
    await tester.pump();
    return h;
  }

  History history() => c.read(historyProvider.notifier);
  bool shows(WindowKind k) => c.read(windowManagerProvider).any((w) => w.kind == k && !w.minimized);

  void focus(WidgetTester tester, String label) =>
      FocusManager.instance.rootScope.descendants.lastWhere((n) => n.debugLabel == label).requestFocus();

  Future<bool> press(WidgetTester tester, SingleActivator a) async {
    final mods = [
      if (a.control) LogicalKeyboardKey.controlLeft,
      if (a.shift) LogicalKeyboardKey.shiftLeft,
      if (a.alt) LogicalKeyboardKey.altLeft,
    ];
    for (final m in mods) {
      await tester.sendKeyDownEvent(m);
    }
    final done = await tester.sendKeyDownEvent(a.trigger);
    await tester.sendKeyUpEvent(a.trigger);
    for (final m in mods.reversed) {
      await tester.sendKeyUpEvent(m);
    }
    // Not pumpAndSettle: it may be playing.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return done;
  }

  Future<int> clip(WidgetTester tester, {int lane = 0, int frame = 0}) async {
    final id = await c.read(projectProvider.notifier).addFileAt('/abc.wav', lane: lane, frame: frame);
    await tester.pumpAndSettle();
    return id;
  }

  Future<int> rollWithNotes(WidgetTester tester) async {
    final rack = c.read(channelRackProvider.notifier);
    final ch = rack.addSynth();
    c.read(selectedChannelProvider.notifier).select(ch);
    final notes = [
      NoteModel(id: newNoteId(), start: 0, length: 24, pitch: 60),
      NoteModel(id: newNoteId(), start: 24, length: 24, pitch: 62),
    ];
    rack.commitNotes(ch, const [], notes, label: 'Edit notes');
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await tester.pumpAndSettle();
    focus(tester, 'pianoRoll');
    await tester.pumpAndSettle();
    return ch;
  }

  group('shortcut table', () {
    test('ids are unique and no two of one place share their keys', () {
      expect({for (final s in kShortcuts) s.id}, hasLength(kShortcuts.length));
      final seen = <String>{};
      for (final s in kShortcuts) {
        expect(seen.add('${s.section}|${shortcutText(s.keys)}'), isTrue, reason: s.id);
      }
      expect(shortcutText(shortcutOf('saveAs')), 'Ctrl+Shift+S');
      expect(shortcutText(shortcutOf('play')), 'Espaço');
    });

    for (final (section, label, kind) in [
      (ShortcutSection.pianoRoll, 'pianoRoll', WindowKind.pianoRoll),
      (ShortcutSection.channelRack, 'channelRack', WindowKind.channelRack),
      (ShortcutSection.mixer, 'mixer', WindowKind.mixer),
      (ShortcutSection.playlist, 'playlist', null),
    ]) {
      testWidgets('every key listed for ${section.label} works there', (tester) async {
        for (final s in kShortcuts.where((s) => s.section == section)) {
          await pump(tester);
          await rollWithNotes(tester);
          c.read(pianoRollViewProvider.notifier).select({
            for (final n in c.read(selectedChannelModelProvider)!.notes) n.id,
          });
          if (kind != null) c.read(windowManagerProvider.notifier).open(kind);
          await tester.pumpAndSettle();
          focus(tester, label);
          await tester.pump();
          expect(await press(tester, s.keys), isTrue, reason: s.id);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(minutes: 1));
        }
      });
    }

    testWidgets('every general key works with nothing focused', (tester) async {
      const general = [ShortcutSection.file, ShortcutSection.edit, ShortcutSection.transport, ShortcutSection.patterns, ShortcutSection.view];
      for (final s in kShortcuts.where((s) => general.contains(s.section))) {
        await pump(tester);
        expect(await press(tester, s.keys), isTrue, reason: s.id);
        c.read(projectProvider.notifier).stopToStart();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(minutes: 1));
      }
    });
  });

  /// What each key does, by its id: how to see it, and what is seen after it
  /// (never before it).
  Map<String, (Object? Function(), Object?)> effects() {
    PianoRollView roll() => c.read(pianoRollViewProvider);
    PlaylistView pl() => c.read(playlistViewProvider);
    ProjectModel project() => c.read(projectProvider);
    Object? step() => history().lastLabel;
    Object? pitches() => [for (final n in c.read(selectedChannelModelProvider)!.notes) n.pitch].join(' ');
    int clips() => c.read(projectProvider.notifier).allClips.length;
    int channels() => c.read(channelRackProvider).length;
    Object? inserts() => [for (final x in c.read(channelRackProvider)) x.insert].join(' ');
    Object? names() => [for (final m in c.read(mixerProvider).sublist(1, 5)) m.name == 'Voz' ? 1 : 0].join();
    (Object? Function(), Object?) window(WindowKind k) => (() => shows(k), true);
    (Object? Function(), Object?) tool(PianoTool t) => (() => roll().tool, t);
    (Object? Function(), Object?) plTool(PlaylistTool t) => (() => pl().tool, t);
    (Object? Function(), Object?) dialog(NoteToolKind k) => (() => c.read(noteToolDialogProvider), k);
    return {
      'new': (clips, 0),
      'open': (asked.join, 'open'),
      'save': (asked.join, 'save'),
      'saveAs': (asked.join, 'save'),
      'import': (asked.join, 'audio'),
      'export': window(WindowKind.export),
      'undo': (() => c.read(patternsProvider).patterns.first.name, 'Pattern 1'),
      'redo': (() => c.read(patternsProvider).patterns.first.name, 'Refrão'),
      'cut': (clips, 0),
      'copy': (() => c.read(editCommandsProvider).blocked(EditAction.paste, (target: EditTarget.playlist, text: null)), null),
      'paste': (clips, 2),
      'duplicate': (clips, 2),
      'delete': (clips, 0),
      'selectAll': (() => pl().selection.length, 1),
      'play': (() => project().isPlaying, true),
      'pause': (() => project().isPlaying, false),
      'song': (() => project().songMode, true),
      'record': (() => c.read(recordingProvider).record, true),
      'waitNote': (() => c.read(noteRecordingProvider).wait, true),
      'typing': (() => c.read(typingPianoProvider).on, true),
      'linkSeveral': (() => c.read(controllerLinksProvider).several, true),
      'nextPattern': (() => c.read(patternsProvider).patterns.length, 2),
      'renamePattern': (() => c.read(patternRenameRequestProvider), 1),
      'playlist': (() => FocusManager.instance.primaryFocus?.debugLabel, 'playlist'),
      'channelRack': window(WindowKind.channelRack),
      'pianoRoll': window(WindowKind.pianoRoll),
      'mixer': window(WindowKind.mixer),
      'picker': (() => c.read(pluginPickerProvider), true),
      'clock': window(WindowKind.clock),
      'performance': window(WindowKind.performance),
      'scenes': (() => c.read(scenesProvider) != null, true),
      'browser': (() => c.read(browserVisibleProvider), false),
      'settings': window(WindowKind.settings),
      'projectSettings': (() => shows(WindowKind.settings) ? c.read(settingsTabProvider) : null, 'project'),
      'closeAll': (() => c.read(windowManagerProvider).length, 0),
      'plDraw': plTool(PlaylistTool.draw),
      'plPaint': plTool(PlaylistTool.paint),
      'plDelete': plTool(PlaylistTool.delete),
      'plMute': plTool(PlaylistTool.mute),
      'plSlice': plTool(PlaylistTool.slice),
      'plSelect': plTool(PlaylistTool.select),
      'plSlip': plTool(PlaylistTool.slip),
      'plMarker': (() => c.read(markersProvider).length, 1),
      'plGroup': (step, 'Group tracks'),
      'plInsertTime': (step, 'Insert time'),
      'plRemoveTime': (step, 'Remove time'),
      'prDraw': tool(PianoTool.draw),
      'prPaint': tool(PianoTool.paint),
      'prDelete': tool(PianoTool.delete),
      'prMute': tool(PianoTool.mute),
      'prSlice': tool(PianoTool.slice),
      'prSelect': tool(PianoTool.select),
      'prSlide': (() => roll().slideTool, true),
      'prPorta': (() => roll().portaTool, true),
      'prStepEdit': (() => c.read(stepEditProvider).on, true),
      'prUp': (pitches, '61 61 65'),
      'prDown': (pitches, '59 59 63'),
      'prOctaveUp': (pitches, '72 72 76'),
      'prOctaveDown': (pitches, '48 48 52'),
      'prGhosts': (() => roll().ghosts, true),
      'prQuickQuantize': (step, 'Quantizar'),
      'prQuickChop': (step, 'Picotar'),
      'prGlue': (step, 'Juntar notas'),
      'prQuickLegato': (step, 'Articular'),
      'prQuantize': dialog(NoteToolKind.quantize),
      'prChop': dialog(NoteToolKind.chop),
      'prArticulate': dialog(NoteToolKind.articulate),
      'prStrum': dialog(NoteToolKind.strum),
      'prArpeggiate': dialog(NoteToolKind.arpeggiate),
      'prFlam': dialog(NoteToolKind.flam),
      'prClaw': dialog(NoteToolKind.claw),
      'prLimit': dialog(NoteToolKind.limit),
      'prFlip': dialog(NoteToolKind.flip),
      'prRandomize': dialog(NoteToolKind.randomize),
      'prLevels': dialog(NoteToolKind.scaleLevels),
      'prLfo': dialog(NoteToolKind.lfo),
      'rackGraph': (() => c.read(graphEditorProvider).open, true),
      'rackClone': (channels, 3),
      'rackDelete': (channels, 1),
      'rackGroup': (step, 'Group channels'),
      'mxLook': (() => find.byKey(const Key('mixNameField')).evaluate().length, 1),
      'mxRoute': (inserts, '3 0'),
      'mxRouteMany': (inserts, '3 4'),
      'mxLeft': (names, '0100'),
      'mxRight': (names, '0001'),
      'mxWave': (() => c.read(mixerViewProvider).wave, true),
    };
  }

  testWidgets('every key of the table does what its label says', (tester) async {
    await pump(tester);
    expect(effects().keys.toSet(), {for (final s in kShortcuts) s.id});
    await tester.pumpWidget(const SizedBox());
    final wrong = <String>[];
    for (final s in kShortcuts) {
      await pump(tester);
      final ps = c.read(projectProvider.notifier), pats = c.read(patternsProvider.notifier);
      final id = await clip(tester);
      final view = c.read(playlistViewProvider.notifier);
      final rack = c.read(channelRackProvider.notifier);
      final wm = c.read(windowManagerProvider.notifier);
      final first = rack.addSynth(), second = rack.addSynth();
      c.read(selectedChannelProvider.notifier).select(first);
      rack.commitNotes(first, const [], [
        for (final (start, length, pitch) in [(1, 20, 60), (21, 24, 60), (60, 48, 64)])
          NoteModel(id: newNoteId(), start: start, length: length, pitch: pitch),
      ], label: 'Edit notes');
      // Another state than the one the key brings.
      switch (s.id) {
        case 'undo' || 'redo':
          pats.rename(1, 'Refrão');
          if (s.id == 'redo') await history().undo();
        case 'pause':
          ps.togglePlay();
        case 'closeAll':
          wm.open(WindowKind.mixer);
        case 'plDraw':
          view.setTool(PlaylistTool.mute);
        case 'plInsertTime' || 'plRemoveTime':
          ps.setLoop(0, 96000);
        case 'plGroup':
          await clip(tester, lane: 1);
          view.selectTracks({for (final t in c.read(projectProvider).tracks.take(2)) t.id});
      }
      if (s.id == 'song' && c.read(projectProvider).songMode) ps.toggleSongMode();
      if (s.id != 'selectAll') view.select({id});
      if (s.id == 'paste') c.read(editCommandsProvider).run(EditAction.copy, (target: EditTarget.playlist, text: null));
      final (kind, label) = switch (s.section) {
        ShortcutSection.pianoRoll => (WindowKind.pianoRoll, 'pianoRoll'),
        ShortcutSection.channelRack => (WindowKind.channelRack, 'channelRack'),
        ShortcutSection.mixer => (WindowKind.mixer, 'mixer'),
        _ => (null, s.id == 'playlist' ? 'shell' : 'playlist'),
      };
      if (kind != null) wm.open(kind);
      if (s.section == ShortcutSection.pianoRoll) {
        c.read(pianoRollViewProvider.notifier)
          ..setTool(s.id == 'prMute' ? PianoTool.select : PianoTool.mute)
          ..select({for (final n in c.read(selectedChannelModelProvider)!.notes) n.id});
      }
      if (s.id == 'mxRouteMany') c.read(rackSelectionProvider.notifier).set({first, second});
      if (s.id == 'rackGroup') c.read(rackSelectionProvider.notifier).set({first, second});
      if (s.section == ShortcutSection.mixer) {
        c.read(mixerProvider.notifier).rename(3, 'Voz');
        c.read(selectedInsertProvider.notifier).select(3);
      }
      await tester.pump(const Duration(milliseconds: 400));
      focus(tester, label);
      await tester.pump(const Duration(milliseconds: 50));
      final (seen, want) = effects()[s.id]!;
      final before = seen();
      await press(tester, s.keys);
      if (s.id == 'new' || s.id == 'open') {
        await tester.tap(find.text('Não salvar'));
        await tester.pumpAndSettle();
      }
      if (before == want || seen() != want) wrong.add('${s.id} (${s.label}): $before -> ${seen()}, not $want');
      if (c.read(projectProvider).isPlaying) ps.stopToStart();
      // It would take the letters from the next app too.
      if (c.read(typingPianoProvider).on) c.read(typingPianoProvider.notifier).toggle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    }
    expect(wrong, isEmpty);
  });

  testWidgets('no menu entry is dead: each one does something or says why not', (tester) async {
    await pump(tester);
    for (final m in ['Arquivo', 'Editar', 'Adicionar', 'Patterns', 'Ver', 'Opções', 'Ferramentas', 'Ajuda']) {
      await open(tester, m);
      expect(find.text('em breve'), findsNothing);
      final off = [
        for (final e in find.byType(MenuItemButton).evaluate())
          if ((e.widget as MenuItemButton).onPressed == null) e.widget,
      ];
      for (final w in off) {
        final f = find.byWidget(w);
        expect(await hintOver(tester, f), isNotNull, reason: '$m: ${(w as MenuItemButton).child}');
      }
      await tester.tap(title(m));
      await tester.pumpAndSettle();
    }
  });

  group('Arquivo', () {
    test('the next version never takes a file that is there', () {
      final d = Directory.systemTemp.createTempSync('musian_versions');
      addTearDown(() => d.deleteSync(recursive: true));
      String at(String n) => '${d.path}${Platform.pathSeparator}$n';
      expect(nextVersionPath(at('Noite.musian')), at('Noite_2.musian'));
      File(at('Noite_2.musian')).writeAsStringSync('');
      File(at('Noite_3.musian')).writeAsStringSync('');
      expect(nextVersionPath(at('Noite.musian')), at('Noite_4.musian'));
      expect(nextVersionPath(at('Noite_2.musian')), at('Noite_4.musian'));
      expect(nextVersionPath(at('Noite_9.musian')), at('Noite_10.musian'));
      File(at('Noite_12.musian')).writeAsStringSync('');
      expect(nextVersionPath(at('Noite.musian')), at('Noite_13.musian')); // the newest has the highest
      expect(nextVersionPath(at('NOITE_4.musian')), at('NOITE_13.musian'));
      expect(nextVersionPath(at('_7.musian')), at('_8.musian'));
      expect(nextVersionPath(at('a_99999999999999999999.musian')), at('a_99999999999999999999_2.musian'));
    });

    testWidgets('a new version is written beside the old, which stays', (tester) async {
      await pump(tester);
      final d = Directory.systemTemp.createTempSync('musian_versions');
      addTearDown(() => d.deleteSync(recursive: true));
      final first = '${d.path}${Platform.pathSeparator}Noite.musian';
      await tester.runAsync(() async {
        final doc = captureDocument(c);
        await c.read(projectFileProvider.notifier).writeDocument(first, doc);
        expect(await c.read(projectFileProvider.notifier).open(first), isTrue);
      });
      final bytes = File(first).readAsBytesSync();
      c.read(patternsProvider.notifier).create();
      await tester.pump();
      await tester.runAsync(() async => expect(await c.read(projectFileProvider.notifier).saveNewVersion(), isTrue));
      expect(c.read(projectFileProvider).name, 'Noite_2');
      expect(c.read(projectFileProvider).dirty, isFalse);
      expect(File(first).readAsBytesSync(), bytes);
      await tester.pump();
      await choose(tester, 'Arquivo', 'Abrir pasta do projeto');
      expect(opened.single, endsWith('Noite_2.musian'));
      await tester.pump(const Duration(minutes: 1));
    });
  });

  testWidgets('two windows saving a version at once make two files', (tester) async {
    await pump(tester);
    final d = Directory.systemTemp.createTempSync('musian_versions');
    addTearDown(() => d.deleteSync(recursive: true));
    final path = '${d.path}${Platform.pathSeparator}Noite.musian';
    late List<String> got;
    await tester.runAsync(() async {
      got = [for (var i = 0; i < 3; i++) claimNextVersion(path)];
    });
    expect(got.toSet(), hasLength(3));
    expect(File(got.first).lengthSync(), 0);
    // One that fails to save leaves no empty file behind.
    await tester.runAsync(() async {
      final file = c.read(projectFileProvider.notifier);
      await file.writeDocument(path, captureDocument(c));
      expect(await file.open(path), isTrue);
      final before = d.listSync().length;
      final first = file.saveNewVersion();
      expect(await file.saveNewVersion(), isFalse); // busy
      expect(await first, isTrue);
      expect(d.listSync(), hasLength(before + 1));
      expect(c.read(projectFileProvider).name, 'Noite_5');
    });
    await tester.pump(const Duration(minutes: 1));
  });

  group('Editar', () {
    testWidgets('undo and redo tell the step', (tester) async {
      await pump(tester);
      await open(tester, 'Editar');
      expect(enabled(tester, 'Desfazer'), isFalse);
      await tester.tap(title('Editar'));
      await tester.pumpAndSettle();
      final p = c.read(patternsProvider.notifier);
      p.rename(1, 'Refrão');
      await tester.pump();
      await choose(tester, 'Editar', 'Desfazer: Renomear pattern');
      expect(c.read(patternsProvider).patterns.single.name, 'Pattern 1');
      await choose(tester, 'Editar', 'Refazer: Renomear pattern');
      expect(c.read(patternsProvider).patterns.single.name, 'Refrão');
      await open(tester, 'Editar');
      await tester.tap(find.widgetWithText(SubmenuButton, 'Histórico'));
      await tester.pumpAndSettle();
      await tester.tap(item('Início'));
      await tester.pumpAndSettle();
      expect(history().depth, 0);
    });

    testWidgets('clips: copy, paste, cut, duplicate, delete, select all', (tester) async {
      await pump(tester);
      final id = await clip(tester);
      final ps = c.read(projectProvider.notifier);
      final len = ps.clipById(id)!.info.lengthFrames;
      List<int> starts() => [for (final x in ps.allClips) x.info.startFrame]..sort();
      focus(tester, 'playlist');
      await tester.pump();
      await open(tester, 'Editar');
      expect(enabled(tester, 'Copiar'), isFalse);
      expect(await hintOver(tester, item('Copiar')), 'Nenhum clipe selecionado');
      await tester.tap(item('Selecionar tudo'));
      await tester.pumpAndSettle();
      expect(c.read(playlistViewProvider).selection, {id});
      final depth = history().depth;
      await choose(tester, 'Editar', 'Copiar');
      expect(history().depth, depth);
      await choose(tester, 'Editar', 'Colar');
      expect(starts(), [0, len]);
      expect(history().depth, depth + 1);
      expect(c.read(playlistViewProvider).selection, hasLength(1));
      await history().undo();
      expect(starts(), [0]);
      await history().redo();
      await tester.pumpAndSettle();
      expect(starts(), [0, len]);
      await choose(tester, 'Editar', 'Selecionar tudo');
      await choose(tester, 'Editar', 'Recortar');
      expect(starts(), isEmpty);
      await choose(tester, 'Editar', 'Colar'); // back where they were
      expect(starts(), [0, len]);
      await choose(tester, 'Editar', 'Duplicar');
      expect(starts(), [0, len, len * 2, len * 3]);
      await choose(tester, 'Editar', 'Apagar');
      expect(starts(), [0, len]);
      // The same with the keys the menu shows.
      focus(tester, 'playlist');
      await press(tester, shortcutOf('selectAll'));
      await press(tester, shortcutOf('copy'));
      await press(tester, shortcutOf('paste'));
      expect(starts(), hasLength(4));
      await press(tester, shortcutOf('cut'));
      expect(starts(), hasLength(2));
    });

    testWidgets('after a cut that was undone, a paste goes after the clips', (tester) async {
      await pump(tester);
      final id = await clip(tester);
      final ps = c.read(projectProvider.notifier);
      final len = ps.clipById(id)!.info.lengthFrames;
      List<int> starts() => [for (final x in ps.allClips) x.info.startFrame]..sort();
      const f = (target: EditTarget.playlist, text: null);
      final cmds = c.read(editCommandsProvider);
      c.read(playlistViewProvider.notifier).select({id});
      cmds.run(EditAction.cut, f);
      await history().undo();
      await tester.pumpAndSettle();
      cmds.run(EditAction.paste, f);
      await tester.pumpAndSettle();
      expect(starts(), [0, len]);
      await history().undo();
      await history().undo(); // the project as before the clip
      await tester.pumpAndSettle();
    });

    testWidgets('a paste given up half-way keeps its undo step', (tester) async {
      await pump(tester);
      final ps = c.read(projectProvider.notifier);
      final a = await clip(tester), b = await ps.addFileAt('/def.wav', lane: 1, frame: 0);
      const f = (target: EditTarget.playlist, text: null);
      final cmds = c.read(editCommandsProvider);
      c.read(playlistViewProvider.notifier).select({a, b});
      cmds.run(EditAction.cut, f); // gone, so the paste loads their files
      final depth = history().depth;
      final gate = Completer<void>();
      var loads = 0;
      fake.afterLoad = (_) {
        if (++loads == 1) fake.loadGate = gate;
      };
      cmds.run(EditAction.paste, f);
      await tester.pump();
      ps.abandonLoads(); // what the watchdog of a stuck undo does
      gate.complete();
      await tester.pumpAndSettle();
      expect((ps.allClips.length, history().depth), (1, depth + 1));
      expect(c.read(hintProvider), 'Alguns clipes não puderam ser colados');
      fake
        ..loadGate = null
        ..afterLoad = null;
      await history().undo();
      await tester.pumpAndSettle();
      expect(ps.allClips, isEmpty);
    });

    testWidgets('a paste whose project is replaced leaves nothing', (tester) async {
      await pump(tester);
      final a = await clip(tester);
      final ps = c.read(projectProvider.notifier);
      c.read(playlistViewProvider.notifier).select({a});
      final cmds = c.read(editCommandsProvider);
      const f = (target: EditTarget.playlist, text: null);
      cmds.run(EditAction.cut, f);
      final gate = fake.loadGate = Completer<void>();
      cmds.run(EditAction.paste, f);
      await tester.pump();
      await c.read(projectFileProvider.notifier).newProject();
      gate.complete();
      await tester.pumpAndSettle();
      expect((ps.allClips.length, history().depth), (0, 0));
    });

    testWidgets('fewer undo levels count at once', (tester) async {
      await pump(tester);
      for (var i = 0; i < 40; i++) {
        c.read(patternsProvider.notifier).rename(1, 'P$i');
      }
      final set = c.read(settingsProvider.notifier);
      final rev = c.read(historyProvider).revision;
      set.setUndoLevels(kMinUndoLevels);
      await tester.pump();
      expect(history().depth, kMinUndoLevels);
      expect(c.read(historyProvider).revision, rev); // the project did not change
      set.setUndoLevels(200);
      await history().goTo(0);
      expect(c.read(patternsProvider).patterns.single.name, 'P${39 - kMinUndoLevels}');
    });

    testWidgets('clips of another project are not pasted', (tester) async {
      await pump(tester);
      final id = await clip(tester);
      c.read(playlistViewProvider.notifier).select({id});
      c.read(editCommandsProvider).run(EditAction.copy, (target: EditTarget.playlist, text: null));
      await c.read(projectFileProvider.notifier).newProject();
      await tester.pumpAndSettle();
      expect(c.read(editCommandsProvider).blocked(EditAction.paste, (target: EditTarget.playlist, text: null)), isNotNull);
    });

    testWidgets('a locked track keeps its clips', (tester) async {
      await pump(tester);
      final id = await clip(tester);
      c.read(playlistViewProvider.notifier).select({id});
      final ps = c.read(projectProvider.notifier);
      history().run(SetTrackPropsCommand(ps.clipById(id)!.info.trackId, 'Lock track', locked: true));
      final cmds = c.read(editCommandsProvider);
      const f = (target: EditTarget.playlist, text: null);
      cmds.run(EditAction.cut, f);
      cmds.run(EditAction.delete, f);
      await tester.pumpAndSettle();
      expect(ps.allClips, hasLength(1));
    });

    testWidgets('notes in the Piano Roll, one step each', (tester) async {
      await pump(tester);
      await clip(tester);
      await rollWithNotes(tester);
      List<int> starts() => [for (final n in c.read(selectedChannelModelProvider)!.notes) n.start]..sort();
      await choose(tester, 'Editar', 'Selecionar tudo');
      expect(c.read(pianoRollViewProvider).selection, hasLength(2));
      final d = history().depth;
      await choose(tester, 'Editar', 'Recortar');
      expect(starts(), isEmpty);
      expect(history().depth, d + 1);
      await choose(tester, 'Editar', 'Colar');
      expect(starts(), [0, 24]);
      expect(history().depth, d + 2);
      await choose(tester, 'Editar', 'Duplicar');
      expect(starts(), hasLength(4));
      await choose(tester, 'Editar', 'Apagar');
      expect(starts(), hasLength(2));
      expect(c.read(projectProvider.notifier).allClips, hasLength(1)); // the Playlist was left alone
      focus(tester, 'pianoRoll');
      await press(tester, shortcutOf('selectAll'));
      await press(tester, shortcutOf('cut'));
      expect(starts(), isEmpty);
    });

    testWidgets('channels in the rack, with its own keys', (tester) async {
      await pump(tester);
      final rack = c.read(channelRackProvider.notifier);
      rack.addSynth();
      rack.addSynth();
      c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
      await tester.pumpAndSettle();
      focus(tester, 'channelRack');
      await tester.pump();
      await choose(tester, 'Editar', 'Selecionar tudo');
      expect(c.read(rackSelectionProvider), hasLength(2));
      await open(tester, 'Editar');
      expect(enabled(tester, 'Copiar'), isFalse);
      expect(keysOf(tester, 'Duplicar'), shortcutOf('rackClone'));
      expect(keysOf(tester, 'Apagar'), shortcutOf('rackDelete'));
      await tester.tap(item('Duplicar'));
      await tester.pumpAndSettle();
      expect(c.read(channelRackProvider), hasLength(4));
      await choose(tester, 'Editar', 'Apagar');
      expect(c.read(channelRackProvider), hasLength(2));
    });

    /// A selected clip and two channels, the keyboard left alone.
    Future<({int clip, List<int> channels})> scene(WidgetTester tester) async {
      await pump(tester);
      final id = await clip(tester);
      final rack = c.read(channelRackProvider.notifier);
      final chs = [rack.addSynth(), rack.addSynth()];
      c.read(playlistViewProvider.notifier).select({id});
      await tester.pumpAndSettle();
      focus(tester, 'playlist');
      await tester.pump();
      return (clip: id, channels: chs);
    }

    int clips() => c.read(projectProvider.notifier).allClips.length;

    for (final (name, kind, key) in [
      ('Mixer', WindowKind.mixer, 'mixer'),
      ('the synth window', WindowKind.synth, null),
      ('Configurações', WindowKind.settings, null),
    ]) {
      testWidgets('Del and Ctrl+B leave the Playlist alone after a click in $name', (tester) async {
        final s = await scene(tester);
        final wm = c.read(windowManagerProvider.notifier);
        kind == WindowKind.synth ? wm.openSynth(s.channels.first) : wm.open(kind);
        await tester.pumpAndSettle();
        // A plain click on the window (its title), as when it is moved.
        await tester.tap(find.descendant(of: find.byKey(ValueKey(kind)), matching: find.byKey(const Key('window-title'))));
        if (key != null) focus(tester, key);
        await tester.pumpAndSettle();
        final depth = history().depth;
        await press(tester, shortcutOf('delete'));
        await press(tester, shortcutOf('duplicate'));
        expect((clips(), history().depth), (1, depth));
        await open(tester, 'Editar');
        expect((enabled(tester, 'Apagar'), enabled(tester, 'Duplicar')), (false, false));
      });
    }

    for (final (from, kind) in [
      ('the Browser search', WindowKind.synth),
      ('the Browser search', WindowKind.mixer),
      ('a field of Projeto', WindowKind.mixer),
    ]) {
      testWidgets('typing in $from and then a click on the ${kind.name} window: the keyboard is there', (tester) async {
        final s = await scene(tester);
        final wm = c.read(windowManagerProvider.notifier);
        if (from.contains('Projeto')) openSettings(wm, c.read(settingsTabProvider.notifier), 'project');
        kind == WindowKind.synth ? wm.openSynth(s.channels.first) : wm.open(kind);
        wm.move(kind, const Offset(0, 500), wm.workspace); // below Configurações
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key(from.contains('Projeto') ? 'set-title' : 'browserSearch')), warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(isTypingText, isTrue);
        final window = find.byKey(ValueKey(kind));
        await tester.tap(find.descendant(of: window, matching: find.byKey(const Key('window-title'))));
        await tester.pumpAndSettle();
        final at = FocusManager.instance.primaryFocus!.context!;
        expect(find.descendant(of: window, matching: find.byWidget(at.widget)), findsOneWidget);
        await press(tester, shortcutOf('delete'));
        expect(clips(), 1);
      });
    }

    testWidgets('in the Channel Rack Del and Ctrl+B do nothing; the menu has its keys', (tester) async {
      final s = await scene(tester);
      c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
      await tester.pumpAndSettle();
      focus(tester, 'channelRack');
      await tester.pump();
      for (final sel in [<int>{}, {s.channels.first}]) {
        c.read(rackSelectionProvider.notifier).set(sel);
        for (final key in ['delete', 'duplicate']) {
          await press(tester, shortcutOf(key));
          expect((clips(), c.read(channelRackProvider).length), (1, 2), reason: '$key $sel');
        }
      }
      await open(tester, 'Editar');
      expect((enabled(tester, 'Apagar'), keysOf(tester, 'Apagar')), (true, shortcutOf('rackDelete')));
      expect(keysOf(tester, 'Duplicar'), shortcutOf('rackClone'));
      await tester.tap(title('Editar'));
      await tester.pumpAndSettle();
      // The channel on show is not a selection.
      c.read(rackSelectionProvider.notifier).set(const {});
      c.read(selectedChannelProvider.notifier).select(s.channels.first);
      await open(tester, 'Editar');
      expect(enabled(tester, 'Apagar'), isFalse);
    });

    testWidgets('nothing works behind a panel of Ajuda; the Playlist has its keys back after', (tester) async {
      await scene(tester);
      for (final e in ['Sobre o Musian', 'Atalhos do teclado']) {
        await open(tester, 'Ajuda');
        await tester.tap(find.byWidgetPredicate((w) => w is MenuItemButton && (w.child as Text).data!.startsWith(e.split(' ').first)).last);
        await tester.pumpAndSettle();
        expect(c.read(shellPanelProvider), isNotNull);
        if (e.startsWith('Atalhos')) focus(tester, 'shellPanel');
        await tester.pump();
        for (final id in ['delete', 'duplicate', 'record', 'play', 'mixer', 'nextPattern', 'undo']) {
          await press(tester, shortcutOf(id));
        }
        expect(clips(), 1, reason: e);
        expect(c.read(recordingProvider).record, isFalse);
        expect(c.read(projectProvider).isPlaying, isFalse);
        expect(shows(WindowKind.mixer), isFalse);
        expect(c.read(patternsProvider).patterns, hasLength(1));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(c.read(shellPanelProvider), isNull);
      }
      focus(tester, 'playlist');
      await tester.pump();
      await press(tester, shortcutOf('delete'));
      expect(clips(), 0);
    });

    testWidgets('with a text field focused, on its text', (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
        if (call.method == 'Clipboard.getData') return {'text': clipboard};
        if (call.method == 'Clipboard.hasStrings') return {'value': clipboard != null};
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pump(tester);
      final id = await clip(tester);
      c.read(playlistViewProvider.notifier).select({id});
      openSettings(c.read(windowManagerProvider.notifier), c.read(settingsTabProvider.notifier), 'project');
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('set-title'));
      String text() => tester.widget<TextField>(field).controller!.text;
      await tester.tap(field);
      await tester.enterText(field, 'Noite');
      await tester.pump(const Duration(seconds: 1));
      await choose(tester, 'Editar', 'Selecionar tudo');
      await choose(tester, 'Editar', 'Recortar');
      expect((text(), clipboard), ('', 'Noite'));
      await choose(tester, 'Editar', 'Colar');
      expect(text(), 'Noite');
      await choose(tester, 'Editar', 'Selecionar tudo');
      await choose(tester, 'Editar', 'Apagar');
      expect(text(), '');
      await tester.pump(const Duration(seconds: 1));
      final depth = history().depth;
      await choose(tester, 'Editar', 'Desfazer');
      expect(text(), 'Noite');
      expect(history().depth, greaterThanOrEqualTo(depth)); // the text's own undo
      expect(c.read(projectProvider.notifier).allClips, hasLength(1));
    });
  });

  group('Adicionar', () {
    testWidgets('an effect goes to the selected insert, a layer to the rack', (tester) async {
      await pump(tester);
      c.read(selectedInsertProvider.notifier).select(2);
      await open(tester, 'Adicionar');
      await tester.tap(find.text('Efeito'));
      await tester.pumpAndSettle();
      final fx = c.read(pluginCatalogProvider).firstWhere((e) => e.isEffect);
      await tester.tap(find.text(fx.category).last);
      await tester.pumpAndSettle();
      await tester.tap(item(fx.name));
      await tester.pumpAndSettle();
      expect(c.read(mixerProvider)[2].slots.first.isEmpty, isFalse);
      await choose(tester, 'Adicionar', 'Layer');
      expect(c.read(channelRackProvider).single.isLayer, isTrue);
    });

    testWidgets('automation of the last knob touched', (tester) async {
      await pump(tester);
      await open(tester, 'Adicionar');
      expect(enabled(tester, 'Automação do último controle'), isFalse);
      await tester.tap(title('Adicionar'));
      await tester.pumpAndSettle();
      c.read(channelRackProvider.notifier).addSynth();
      c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(const Key('chVol0')), const Offset(0, -20));
      await tester.pumpAndSettle();
      final last = c.read(lastTouchedProvider)!;
      expect(last.target.kind, kAutoChannelVolume);
      await open(tester, 'Adicionar');
      await tester.tap(item('Automação: ${last.name}'));
      await tester.pumpAndSettle();
      final a = c.read(automationsProvider).single;
      expect(a.target, last.target);
      expect(a.points.first.v, closeTo(c.read(lastTouchedProvider)!.norm, 1e-6));
      await c.read(projectFileProvider.notifier).newProject();
      expect(c.read(lastTouchedProvider), isNull);
    });
  });

  group('Patterns', () {
    testWidgets('split by channel, order and colour are one step each', (tester) async {
      await pump(tester);
      final ch = await rollWithNotes(tester);
      final rack = c.read(channelRackProvider.notifier);
      final ch2 = rack.addSynth();
      await open(tester, 'Patterns');
      expect(enabled(tester, 'Dividir por canal'), isFalse); // one channel only
      await tester.tap(title('Patterns'));
      await tester.pumpAndSettle();
      rack.commitNotes(ch2, const [], [NoteModel(id: newNoteId(), start: 0, length: 24, pitch: 50)], label: 'Edit notes');
      await tester.pump();
      final d = history().depth;
      await choose(tester, 'Patterns', 'Dividir por canal');
      final ps = c.read(patternsProvider).patterns;
      expect(ps, hasLength(3));
      expect(history().depth, d + 1);
      expect(c.read(patternsProvider).current, 1);
      expect(ps[0].channels.keys.toSet(), {ch, ch2}); // the original stays as it was
      expect(ps[1].channels.keys, [ch]);
      expect(ps[1].channels[ch]!.notes, hasLength(2));
      expect(ps[2].channels.keys, [ch2]);
      await history().undo();
      expect(c.read(patternsProvider).patterns, hasLength(1));
      await history().redo();
      expect(c.read(patternsProvider).patterns, hasLength(3));

      await choose(tester, 'Patterns', 'Mover para baixo');
      expect([for (final p in c.read(patternsProvider).patterns) p.id].indexOf(1), 1);
      await history().undo();
      expect(c.read(patternsProvider).patterns.first.id, 1);
      await open(tester, 'Patterns');
      expect(enabled(tester, 'Mover para cima'), isFalse);
      await tester.tap(find.text('Cor'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('patternColor3')));
      await tester.pumpAndSettle();
      expect(c.read(patternsProvider).patterns.first.colorIndex, 3);
      await history().undo();
      expect(c.read(patternsProvider).patterns.first.colorIndex, 0);
    });

    testWidgets('new is always new; next empty takes one that is there', (tester) async {
      await pump(tester);
      await choose(tester, 'Patterns', 'Novo');
      await choose(tester, 'Patterns', 'Novo');
      expect(c.read(patternsProvider).patterns, hasLength(3));
      c.read(patternsProvider.notifier).select(1);
      await tester.pump();
      await choose(tester, 'Patterns', 'Próximo vazio');
      expect(c.read(patternsProvider).patterns, hasLength(3));
      expect(c.read(patternsProvider).current, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<EditableText>(), isNotNull);
    });
  });

  group('Ver', () {
    testWidgets('closes, arranges and lays out the windows', (tester) async {
      await pump(tester);
      final wm = c.read(windowManagerProvider.notifier);
      for (final k in [WindowKind.channelRack, WindowKind.mixer, WindowKind.pianoRoll]) {
        wm.open(k);
      }
      await tester.pumpAndSettle();
      await choose(tester, 'Ver', 'Organizar janelas');
      final rects = [for (final w in c.read(windowManagerProvider)) w.rect];
      for (final (i, a) in rects.indexed) {
        for (final b in rects.skip(i + 1)) {
          expect(a.overlaps(b), isFalse, reason: '$a $b');
        }
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.pumpAndSettle();
      expect(c.read(windowManagerProvider), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.space); // the keyboard is still the shell's
      await tester.pump();
      expect(c.read(projectProvider).isPlaying, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      Future<void> layout(String name) async {
        await open(tester, 'Ver');
        await tester.tap(find.text('Layouts'));
        await tester.pumpAndSettle();
        await tester.tap(item(name));
        await tester.pumpAndSettle();
      }

      await layout('Composição');
      expect((shows(WindowKind.channelRack), shows(WindowKind.pianoRoll), shows(WindowKind.mixer)), (true, true, false));
      wm.move(WindowKind.channelRack, const Offset(33, 11), const Size(1400, 800));
      final mine = c.read(windowManagerProvider).firstWhere((w) => w.kind == WindowKind.channelRack).rect;
      await layout('Guardar como meu layout');
      await layout('Mixagem');
      expect((shows(WindowKind.channelRack), shows(WindowKind.mixer)), (false, true));
      await layout('Meu layout');
      expect((shows(WindowKind.mixer), shows(WindowKind.pianoRoll)), (false, true));
      expect(c.read(windowManagerProvider).firstWhere((w) => w.kind == WindowKind.channelRack).rect, mine);
      c.read(appSettingsProvider.notifier).set('windows', 'layout', [7, {'kind': 'mixer'}, {'kind': 'nada', 'rect': [0, 0, 1, 1]}]);
      await tester.pump();
      await layout('Meu layout'); // damaged: nothing breaks
      expect(tester.takeException(), isNull);
    });

    testWidgets('every window can be opened from the menu', (tester) async {
      await pump(tester);
      final rack = c.read(channelRackProvider.notifier);
      final ch = rack.addSynth();
      c.read(selectedChannelProvider.notifier).select(ch);
      c.read(selectedInsertProvider.notifier).select(1);
      c.read(mixerProvider.notifier).setFx(1, 0, 2);
      c.read(automationsProvider.notifier).createClip(const AutoTarget(kAutoTempo), 'Tempo', .5);
      await tester.pumpAndSettle();
      for (final (name, kind) in [
        ('Channel Rack', WindowKind.channelRack),
        ('Piano Roll', WindowKind.pianoRoll),
        ('Mixer', WindowKind.mixer),
        ('Janela do canal', WindowKind.synth),
        ('Janela do efeito', WindowKind.effect),
        ('Editor de automação', WindowKind.automation),
        ('Configurações', WindowKind.settings),
      ]) {
        await choose(tester, 'Ver', name);
        expect(shows(kind), isTrue, reason: name);
        c.read(windowManagerProvider.notifier).closeAll();
        await tester.pumpAndSettle();
      }
    });
  });

  testWidgets('Opções opens each tab', (tester) async {
    await pump(tester);
    for (final t in settingsTabs) {
      await choose(tester, 'Opções', '${t.label}…');
      expect((shows(WindowKind.settings), c.read(settingsTabProvider)), (true, t.id));
    }
  });

  testWidgets('Ferramentas: the audio editor opens on the selected clip', (tester) async {
    await pump(tester);
    final id = await clip(tester);
    await open(tester, 'Ferramentas');
    expect(enabled(tester, 'Editor de áudio'), isFalse);
    await tester.tap(title('Ferramentas'));
    await tester.pumpAndSettle();
    c.read(playlistViewProvider.notifier).select({id});
    await tester.pump();
    await choose(tester, 'Ferramentas', 'Editor de áudio');
    expect(shows(WindowKind.audioEditor), isTrue);
    expect(c.read(audioEditorProvider), isNotNull);
  });

  group('Ajuda', () {
    testWidgets('the list of shortcuts searches; Esc closes', (tester) async {
      await pump(tester);
      await choose(tester, 'Ajuda', 'Atalhos do teclado');
      expect(find.byKey(const Key('shortcutsPanel')), findsOneWidget);
      expect(find.text('Salvar como…'), findsOneWidget);
      expect(find.text('Ctrl+Shift+S'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('shortcutsSearch')), 'visao geral xyz');
      await tester.pump();
      expect(find.text('Nada encontrado'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('shortcutsSearch')), 'f12');
      await tester.pump();
      expect(find.text('Fechar todas as janelas'), findsOneWidget);
      expect(find.text('Salvar como…'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shortcutsPanel')), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pumpAndSettle();
      expect(shows(WindowKind.channelRack), isTrue);
    });

    testWidgets('about shows the version; data folder opens', (tester) async {
      await pump(tester);
      await choose(tester, 'Ajuda', 'Sobre o Musian');
      expect(find.textContaining(kMusianVersion), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('aboutPanel')), findsNothing);
      await choose(tester, 'Ajuda', 'Pasta de dados');
      expect(opened, ['C:/dados']);
    });

    test('the version is the one of the package', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: $kMusianVersion+'));
    });
  });
}
