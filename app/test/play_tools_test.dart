import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/audio_editor.dart' show documentsRootProvider;
import 'package:musian/state/autosave.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/note_recording.dart';
import 'package:musian/state/patterns.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/step_edit.dart';
import 'package:musian/theme/musian_palette.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/controls/knob.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

typedef L = LogicalKeyboardKey;

/// Set to a folder to also write what the tests see there (PNG).
final String? shots = Platform.environment['MUSIAN_SHOTS'];

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late int ch;
  final root = GlobalKey();

  setUpAll(() async {
    if (shots == null) return;
    // Real letters and icons in the pictures.
    Future<void> font(String family, String path) async {
      final f = File(path);
      if (!f.existsSync()) return;
      await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
    }

    await font('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    await font('Segoe UI Variable', 'C:/Windows/Fonts/segoeui.ttf');
    await font('JetBrainsMono', 'assets/fonts/JetBrainsMono-Regular.ttf');
  });

  Future<void> start(WidgetTester t) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    t.view.physicalSize = const Size(1440, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(RepaintBoundary(
        key: root, child: UncontrolledProviderScope(container: c, child: const MusianApp())));
    await t.pump();
    ch = c.read(channelRackProvider.notifier).addSynth();
    await t.pump();
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    c.dispose();
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (shots == null) return;
    // Text without a family has the platform's font in the app, boxes in tests.
    InlineSpan real(InlineSpan s) => s is! TextSpan
        ? s
        : TextSpan(
            text: s.text,
            children: [for (final x in s.children ?? const <InlineSpan>[]) real(x)],
            style: s.style?.fontFamily == null
                ? (s.style ?? const TextStyle()).copyWith(fontFamily: 'Segoe UI Variable')
                : s.style);
    void visit(RenderObject r) {
      if (r is RenderParagraph) r.text = real(r.text);
      r.visitChildren(visit);
    }

    visit(root.currentContext!.findRenderObject()!);
    await t.pump();
    await t.runAsync(() async {
      final img = await (root.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> ctrl(WidgetTester t, L k, {bool shift = false}) async {
    await t.sendKeyDownEvent(L.controlLeft);
    if (shift) await t.sendKeyDownEvent(L.shiftLeft);
    await t.sendKeyEvent(k);
    if (shift) await t.sendKeyUpEvent(L.shiftLeft);
    await t.sendKeyUpEvent(L.controlLeft);
    await t.pump();
  }

  void play(int pitch, int id, {required bool on}) => fake.midiQueue.add(MidiEvent(
      type: on ? MidiEventType.noteOn : MidiEventType.noteOff, data: pitch, value: .6, channel: ch, note: id));
  void poll() => c.read(midiInputsProvider.notifier).poll();
  List<(int, int, int)> notes() => [
        for (final n in c.read(patternsProvider).currentPattern.dataFor(ch).notes) (n.start, n.length, n.pitch),
      ];

  Future<void> openRoll(WidgetTester t) async {
    c.read(selectedChannelProvider.notifier).select(ch);
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('prTool-draw')));
    await t.pump();
  }

  testWidgets('the record menu sets what is recorded', (t) async {
    await start(t);
    await t.tap(find.byKey(const Key('record')), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    for (final k in ['recNotes', 'recAudio', 'recReplace', 'recLoop', 'recQuantize', 'recQuantize-32']) {
      await t.tap(find.byKey(Key(k)));
      await t.pumpAndSettle();
    }
    final s = c.read(noteRecordingProvider);
    expect((s.notes, s.audio, s.replace, s.loop, s.quantize), (false, false, true, false, 32));
    await t.tap(find.byKey(const Key('recMerge')));
    await t.pump();
    expect(c.read(noteRecordingProvider).replace, isFalse);
    await ctrl(t, L.keyI, shift: true);
    expect(c.read(noteRecordingProvider).wait, isTrue);
    await end(t);
  });

  testWidgets('step edit: a chord is written at the cursor, which moves one snap', (t) async {
    await start(t);
    await openRoll(t);
    await ctrl(t, L.keyE);
    expect(c.read(stepEditProvider).on, isTrue);
    final depth = c.read(historyProvider.notifier).depth;
    play(60, 1, on: true);
    play(64, 2, on: true);
    play(60, 1, on: false);
    poll();
    expect(notes(), isEmpty); // a key is still down
    play(64, 2, on: false);
    poll();
    expect(notes(), [(0, 24, 64), (0, 24, 60)]);
    expect(c.read(historyProvider.notifier).depth, depth + 1);
    expect(c.read(stepEditProvider).tick, 24);
    await t.sendKeyEvent(L.arrowRight);
    play(62, 3, on: true);
    play(62, 3, on: false);
    poll();
    expect(notes().last, (48, 24, 62));
    await t.sendKeyEvent(L.arrowLeft);
    expect(c.read(stepEditProvider).tick, 48);
    c.read(pianoRollViewProvider.notifier).setSnap(Snap.beat);
    // The end of the pattern leads to its start.
    c.read(stepEditProvider.notifier).moveTo(360);
    expect(c.read(stepEditProvider).tick, 288);
    play(70, 4, on: true);
    play(70, 4, on: false);
    poll();
    expect(notes().last, (288, 96, 70));
    expect(c.read(stepEditProvider).tick, 0);
    await end(t);
  });

  testWidgets('step edit: a click on the ruler moves the cursor; it ends with the Piano Roll', (t) async {
    await start(t);
    await openRoll(t);
    await t.tap(find.byKey(const Key('prStepEdit')));
    await t.pump();
    final v = c.read(pianoRollViewProvider);
    await t.tapAt(t.getTopLeft(find.byKey(const Key('prRuler'))) + Offset(v.tickToX(100), 8));
    await t.pump();
    expect(c.read(stepEditProvider).tick, 96);
    c.read(windowManagerProvider.notifier).close(WindowKind.pianoRoll);
    await t.pumpAndSettle();
    expect(c.read(stepEditProvider).on, isFalse);
    await end(t);
  });

  testWidgets('step edit writes nothing while the song plays', (t) async {
    await start(t);
    await openRoll(t);
    c.read(stepEditProvider.notifier).toggle();
    c.read(projectProvider.notifier).togglePlay();
    play(60, 1, on: true);
    play(60, 1, on: false);
    poll();
    expect(notes(), isEmpty);
    await end(t);
  });

  testWidgets('recover what was played from the Piano Roll menu', (t) async {
    await start(t);
    await openRoll(t);
    play(60, 1, on: true);
    play(60, 1, on: false);
    poll();
    await t.tap(find.byKey(const Key('prToolsMenu')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('prRecover')));
    await t.pumpAndSettle();
    expect(notes(), [(0, 1, 60)]);
    await end(t);
  });

  testWidgets('earlier phrases have a menu of their own', (t) async {
    await start(t);
    await openRoll(t);
    void phrase(int pitch, int at, int id) => fake.midiQueue.addAll([
          MidiEvent(type: MidiEventType.noteOn, data: pitch, value: .6, channel: ch, note: id, clock: at),
          MidiEvent(type: MidiEventType.noteOff, data: pitch, channel: ch, note: id, clock: at + 2500),
        ]);
    phrase(60, 0, 1);
    phrase(64, 48000 * 10, 2);
    phrase(67, 48000 * 20, 3);
    poll();
    Future<void> menu() async {
      await t.tap(find.byKey(const Key('prToolsMenu')));
      await t.pumpAndSettle();
    }

    await menu();
    await t.tap(find.byKey(const Key('prRecoverEarlier')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('prRecover-1')), findsOneWidget);
    await t.tap(find.byKey(const Key('prRecover-0')));
    await t.pumpAndSettle();
    expect(notes(), [(0, 10, 60)]);
    await menu();
    await t.tap(find.byKey(const Key('prRecover')));
    await t.pumpAndSettle();
    expect([for (final n in notes()) n.$3], [67, 60]);
    await menu();
    expect(find.byKey(const Key('prRecoverEarlier')), findsNothing); // one left
    await end(t);
  });

  for (final theme in MusianThemeId.values) {
    testWidgets('MIDI settings work and look right (${theme.name})', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugDisableShadows = shots == null;
      await start(t);
      c.read(settingsProvider.notifier).setTheme(theme);
      fake.midiDevices = [(id: 'keys', name: 'Teclado de 49 teclas'), (id: 'pads', name: 'Pads')];
      fake.midiBusy.add('pads');
      c.read(midiInputsProvider.notifier).start();
      await t.pump(const Duration(milliseconds: 1600));
      await t.tap(find.byKey(const Key('record')), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await shot(t, 'record_menu_${theme.name}');
      await t.tapAt(const Offset(700, 700));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('typingPiano')));
      await t.pump();
      await shot(t, 'typing_button_${theme.name}');
      await t.tap(find.byKey(const Key('typingPiano')), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await shot(t, 'typing_menu_${theme.name}');
      await t.tap(find.byKey(const Key('midiSettings')));
      await t.pumpAndSettle();
      expect(find.text('Teclado de 49 teclas'), findsOneWidget);
      expect(find.text('Em uso por outro programa'), findsWidgets);
      await t.tap(find.byKey(const Key('midiCurve-keys-2')));
      await t.pump();
      expect(c.read(midiInputsProvider).first.curve, MidiCurve.hard);
      fake.midiQueue.add(const MidiEvent(type: MidiEventType.controller, device: 1));
      poll();
      await t.pump();
      c.read(controllerLinksProvider.notifier).learn(const AutoTarget(kAutoInsertVolume, 1), 'Volume (Insert 1)');
      fake.midiQueue.add(const MidiEvent(type: MidiEventType.controller, device: 1, data: 21, value: .5));
      poll();
      await t.pumpAndSettle();
      await shot(t, 'midi_tab_${theme.name}');
      await t.tap(find.byKey(const Key('midiPickup')));
      await t.pump();
      expect(c.read(controllerLinksProvider.notifier).pickup, isFalse);
      // The menu of a linked knob.
      await t.sendKeyEvent(L.escape);
      await t.pumpAndSettle();
      final knob = find.byWidgetPredicate((w) => w is Knob && w.color == KnobColor.yellow).first;
      c.read(controllerLinksProvider.notifier).learn(const AutoTarget(kAutoMasterVolume), 'Volume (Principal)');
      fake.midiQueue.add(const MidiEvent(type: MidiEventType.controller, device: 1, data: 22, value: .5));
      poll();
      await t.pumpAndSettle();
      await t.tap(knob, buttons: kSecondaryButton);
      await t.pumpAndSettle();
      expect(find.text('Desvincular (controlador 22)'), findsOneWidget);
      await shot(t, 'link_menu_${theme.name}');
      await t.tap(find.byKey(const Key('unlinkController')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('typingPiano')), buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('midiSettings')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('unlink-0')));
      await t.pumpAndSettle();
      expect(c.read(controllerLinksProvider).links, isEmpty);
      await t.tap(find.byKey(const Key('midiOn-keys')));
      await t.pump();
      expect(c.read(midiInputsProvider).first.handle, 0);
      await t.sendKeyEvent(L.escape);
      await t.pumpAndSettle();
      await openRoll(t);
      c.read(stepEditProvider.notifier)
        ..toggle()
        ..moveTo(96);
      await t.pumpAndSettle();
      await shot(t, 'step_edit_${theme.name}');
      await end(t);
      debugDefaultTargetPlatformOverride = null;
      debugDisableShadows = true;
    });
  }
}
