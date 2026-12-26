import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/audio_editor.dart' show documentsRootProvider;
import 'package:musian/state/autosave.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/music_theory.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/playlist_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/typing_piano.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

typedef L = LogicalKeyboardKey;
typedef P = PhysicalKeyboardKey;

void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late int ch;

  Future<void> start(WidgetTester t, {bool channel = true}) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
    ]);
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await t.pump();
    if (channel) ch = c.read(channelRackProvider.notifier).addSynth();
    await t.pump();
    fake.calls.clear();
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    c.dispose();
  }

  Future<void> ctrl(WidgetTester t, L k) async {
    await t.sendKeyDownEvent(L.controlLeft);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(L.controlLeft);
    await t.pump();
  }

  Future<void> down(WidgetTester t, L k, P p) => t.sendKeyDownEvent(k, physicalKey: p);
  Future<void> up(WidgetTester t, L k, P p) => t.sendKeyUpEvent(k, physicalKey: p);
  List<String> notes() => [for (final x in fake.calls) if (x.startsWith('liveNote') || x == 'livePanic') x];

  testWidgets('Ctrl+T turns the PC keyboard into two octaves, by key position', (t) async {
    await start(t);
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    expect(notes(), isEmpty); // off at the start
    await ctrl(t, L.keyT);
    expect(c.read(typingPianoProvider).on, isTrue);
    await down(t, L.keyZ, P.keyZ);
    await down(t, L.keyS, P.keyS); // a chord
    await up(t, L.keyZ, P.keyZ);
    await up(t, L.keyS, P.keyS);
    // An AZERTY keyboard: the key where Q is on others.
    await down(t, L.keyA, P.keyQ);
    await up(t, L.keyA, P.keyQ);
    await down(t, L.digit2, P.digit2);
    await up(t, L.digit2, P.digit2);
    expect(notes(), [
      'liveNoteOn:$ch:60', 'liveNoteOn:$ch:61', 'liveNoteOff:$ch:60', 'liveNoteOff:$ch:61',
      'liveNoteOn:$ch:72', 'liveNoteOff:$ch:72', 'liveNoteOn:$ch:73', 'liveNoteOff:$ch:73',
    ]);
    await ctrl(t, L.keyT);
    expect(c.read(typingPianoProvider).on, isFalse);
    await end(t);
  });

  testWidgets('a key held repeats nothing; the octave moves with - and =, also while held', (t) async {
    await start(t);
    await ctrl(t, L.keyT);
    await down(t, L.keyZ, P.keyZ);
    await t.sendKeyRepeatEvent(L.keyZ, physicalKey: P.keyZ);
    await t.sendKeyEvent(L.equal, physicalKey: P.equal);
    await up(t, L.keyZ, P.keyZ); // the note it began
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    await t.sendKeyEvent(L.minus, physicalKey: P.minus);
    await t.sendKeyEvent(L.minus, physicalKey: P.minus);
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    expect([for (final x in notes()) x.split(':').last], ['60', '60', '72', '72', '48', '48']);
    for (var i = 0; i < 20; i++) {
      await t.sendKeyEvent(L.equal, physicalKey: P.equal);
    }
    fake.calls.clear();
    await down(t, L.keyP, P.keyP); // the highest key still is a note
    await up(t, L.keyP, P.keyP);
    expect(notes(), hasLength(2));
    expect(int.parse(notes().first.split(':').last), lessThanOrEqualTo(127));
    await end(t);
  });

  testWidgets('locked to the scale of the Piano Roll; two keys on one note', (t) async {
    await start(t);
    c.read(pianoRollViewProvider.notifier)
      ..setScaleRoot(0)
      ..setScale(Scale.major);
    c.read(typingPianoProvider.notifier).setScaleLock(true);
    await ctrl(t, L.keyT);
    await down(t, L.keyZ, P.keyZ); // C
    await down(t, L.keyS, P.keyS); // C# -> C
    await up(t, L.keyZ, P.keyZ);
    expect(notes(), ['liveNoteOn:$ch:60', 'liveNoteOn:$ch:60']);
    await up(t, L.keyS, P.keyS);
    expect(notes().last, 'liveNoteOff:$ch:60');
    expect(notes(), hasLength(3));
    expect(c.read(appSettingsProvider).get('typing', 'scaleLock', false), isTrue);
    await end(t);
  });

  testWidgets('bare letters are off while on; Ctrl, Alt, Space and Delete are not', (t) async {
    await start(t);
    final song = c.read(projectProvider).songMode;
    await ctrl(t, L.keyT);
    for (final (k, p) in [(L.keyL, P.keyL), (L.keyR, P.keyR), (L.keyE, P.keyE), (L.keyA, P.keyA), (L.keyK, P.keyK)]) {
      await down(t, k, p);
      await up(t, k, p);
    }
    expect(c.read(projectProvider).songMode, song);
    expect(c.read(recordingProvider).record, isFalse);
    expect(c.read(playlistViewProvider).tool, PlaylistTool.draw);
    // Panels with keys of their own too.
    c.read(selectedChannelProvider.notifier).select(ch);
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('prTool-draw'))); // the panel has the keyboard
    await t.pump();
    await down(t, L.keyB, P.keyB);
    await up(t, L.keyB, P.keyB);
    expect(c.read(pianoRollViewProvider).tool, PianoTool.draw);
    await t.sendKeyEvent(L.space);
    expect(c.read(projectProvider).isPlaying, isTrue);
    await t.sendKeyEvent(L.space);
    await ctrl(t, L.keyT);
    await t.sendKeyEvent(L.keyB);
    expect(c.read(pianoRollViewProvider).tool, PianoTool.paint);
    await end(t);
  });

  testWidgets('text fields get their letters', (t) async {
    await start(t);
    await ctrl(t, L.keyT);
    await t.tap(find.byKey(const Key('bpm')));
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(find.byKey(const Key('bpm')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('bpmField')), findsOneWidget);
    fake.calls.clear();
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    await t.sendKeyEvent(L.digit2);
    expect(notes(), isEmpty);
    await end(t);
  });

  testWidgets('losing the window, a text field and turning off let go of every key', (t) async {
    await start(t);
    await ctrl(t, L.keyT);
    await down(t, L.keyZ, P.keyZ);
    await down(t, L.keyX, P.keyX);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(fake.liveNotes, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await up(t, L.keyZ, P.keyZ);
    await up(t, L.keyX, P.keyX);

    await down(t, L.keyZ, P.keyZ);
    expect(fake.liveNotes, hasLength(1));
    await t.tap(find.byKey(const Key('bpm')));
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(find.byKey(const Key('bpm')));
    await t.pumpAndSettle();
    await up(t, L.keyZ, P.keyZ);
    expect(fake.liveNotes, isEmpty);
    await t.sendKeyEvent(L.escape);
    await t.pumpAndSettle();

    await down(t, L.keyZ, P.keyZ);
    expect(fake.liveNotes, hasLength(1));
    c.read(typingPianoProvider.notifier).toggle();
    expect(fake.liveNotes, isEmpty);
    await up(t, L.keyZ, P.keyZ);
    await end(t);
  });

  testWidgets('another channel selected while a key is down: the note ends where it began', (t) async {
    await start(t);
    final b = c.read(channelRackProvider.notifier).addSynth();
    await ctrl(t, L.keyT);
    await down(t, L.keyZ, P.keyZ);
    c.read(selectedChannelProvider.notifier).select(b);
    await up(t, L.keyZ, P.keyZ);
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    expect(notes(), ['liveNoteOn:$ch:60', 'liveNoteOff:$ch:60', 'liveNoteOn:$b:60', 'liveNoteOff:$b:60']);
    await end(t);
  });

  testWidgets('no channel to play: says so', (t) async {
    await start(t, channel: false);
    await ctrl(t, L.keyT);
    await down(t, L.keyZ, P.keyZ);
    await up(t, L.keyZ, P.keyZ);
    expect(notes(), isEmpty);
    expect(c.read(hintProvider), 'Selecione um canal');
    await end(t);
  });

  testWidgets('the toolbar button shows it and its right-click has the options', (t) async {
    await start(t);
    final button = find.byKey(const Key('typingPiano'));
    await t.tap(button);
    await t.pump();
    expect(c.read(typingPianoProvider).on, isTrue);
    await t.tap(button, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('typingScaleLock')));
    await t.pumpAndSettle();
    expect(c.read(typingPianoProvider).scaleLock, isTrue);
    await end(t);
  });
}
