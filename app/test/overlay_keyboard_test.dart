import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/piano_roll_view.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/step_edit.dart';
import 'package:musian/state/typing_piano.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/ui/browser/plugin_picker.dart';
import 'package:musian/ui/piano_roll/tool_dialogs.dart';
import 'package:musian/ui/shell/shell_panel.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

typedef _L = LogicalKeyboardKey;

/// What lies over the windows has the keyboard while it is there: no key edits
/// what is behind, Esc closes it, and the keyboard goes back to where it was.
void main() {
  late FakeEngine fake;
  late ProviderContainer c;
  late int ch;

  Future<void> start(WidgetTester t) async {
    fake = FakeEngine();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      exportSavePickerProvider.overrideWithValue((_) async => 'C:/out/song.wav'),
    ]);
    addTearDown(c.dispose);
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    final rack = c.read(channelRackProvider.notifier);
    ch = rack.addSynth();
    c.read(selectedChannelProvider.notifier).select(ch);
    rack.commitNotes(ch, const [], [
      for (final s in [0, 48]) NoteModel(id: newNoteId(), start: s, length: 24, pitch: 60 + s ~/ 24),
    ], label: 'Edit notes');
    await t.pump(const Duration(milliseconds: 500));
  }

  void focus(String label) =>
      FocusManager.instance.rootScope.descendants.lastWhere((n) => n.debugLabel == label).requestFocus();
  String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

  Future<void> press(WidgetTester t, _L k, {_L? mod}) async {
    if (mod != null) await t.sendKeyDownEvent(mod);
    await t.sendKeyEvent(k);
    if (mod != null) await t.sendKeyUpEvent(mod);
    await t.pump(const Duration(milliseconds: 100));
  }

  /// Keys that edit or play in some window, also after Tab went through all
  /// that can have the keyboard.
  Future<void> keys(WidgetTester t, {bool space = true}) async {
    for (var tabs = 0; tabs < 12; tabs++) {
      await press(t, _L.keyB, mod: _L.controlLeft);
      await press(t, _L.arrowUp);
      await press(t, _L.arrowRight, mod: _L.altLeft);
      await press(t, _L.keyG, mod: _L.controlLeft);
      if (space) await press(t, _L.space);
      await press(t, _L.keyR);
      await press(t, _L.keyA, mod: _L.controlLeft);
      await press(t, _L.delete);
      await press(t, _L.tab);
    }
  }

  Object seen() => [
        for (final n in c.read(channelRackProvider.notifier).byId(ch)!.notes) (n.start, n.pitch),
        c.read(mixerProvider)[1].name, c.read(mixerProvider)[2].name, fake.playing, //
      ].toString();

  final overlays = <String, (void Function(), bool Function())>{
    'Exportar': (
      () => c.read(windowManagerProvider.notifier).open(WindowKind.export),
      () => c.read(windowManagerProvider).any((w) => w.kind == WindowKind.export),
    ),
    'Atalhos': (() => c.read(shellPanelProvider.notifier).open(ShellPanelKind.shortcuts), () => c.read(shellPanelProvider) != null),
    'Sobre': (() => c.read(shellPanelProvider.notifier).open(ShellPanelKind.about), () => c.read(shellPanelProvider) != null),
    'Plugin Picker': (() => c.read(pluginPickerProvider.notifier).toggle(), () => c.read(pluginPickerProvider)),
    'a tool of the Piano Roll': (
      () => c.read(noteToolDialogProvider.notifier).open(NoteToolKind.strum),
      () => c.read(noteToolDialogProvider) != null,
    ),
  };

  for (final MapEntry(key: name, value: (open, isOpen)) in overlays.entries) {
    for (final (kind, label) in [(WindowKind.pianoRoll, 'pianoRoll'), (WindowKind.mixer, 'mixer')]) {
      if (kind == WindowKind.mixer && name.startsWith('a tool')) continue;
      testWidgets('$name over the $label has the keyboard, Esc closes it and gives it back', (t) async {
        await start(t);
        c.read(mixerProvider.notifier).rename(1, 'Voz');
        c.read(selectedInsertProvider.notifier).select(1);
        c.read(windowManagerProvider.notifier).open(kind);
        c.read(pianoRollViewProvider.notifier)
            .select({for (final n in c.read(channelRackProvider.notifier).byId(ch)!.notes) n.id});
        await t.pump(const Duration(milliseconds: 500));
        focus(label);
        await t.pump();
        open();
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));
        // A tool shows its result behind it already.
        final before = seen();
        await keys(t, space: name != 'Sobre'); // Tab and the arrows come to its button there
        expect(isOpen(), isTrue);
        expect(seen(), before);
        await press(t, _L.escape);
        await t.pump(const Duration(milliseconds: 300));
        expect(isOpen(), isFalse);
        expect(focused(), label);
        await t.pump(const Duration(seconds: 20));
      });
    }
  }

  testWidgets('the properties of a note: Esc closes them over the Piano Roll', (t) async {
    await start(t);
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await t.pump(const Duration(milliseconds: 500));
    focus('pianoRoll');
    await t.pump();
    c.read(pianoRollViewProvider.notifier).openProps(c.read(channelRackProvider.notifier).byId(ch)!.notes.first.id);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await press(t, _L.escape);
    expect(c.read(pianoRollViewProvider).propsNote, isNull);
    expect(focused(), 'pianoRoll');
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('Cenas: Ctrl+T turns the PC keyboard off and on, Alt+F4 is of Windows', (t) async {
    await start(t);
    c.read(typingPianoProvider.notifier).toggle();
    c.read(scenesProvider.notifier).open(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    await press(t, _L.digit2);
    expect(c.read(scenesProvider), 0); // a note
    await press(t, _L.keyT, mod: _L.controlLeft);
    expect(c.read(typingPianoProvider).on, isFalse);
    await press(t, _L.digit2);
    expect(c.read(scenesProvider), 1);
    await t.sendKeyDownEvent(_L.altLeft);
    expect(await t.sendKeyDownEvent(_L.f4), isFalse);
    await t.sendKeyUpEvent(_L.f4);
    await t.sendKeyUpEvent(_L.altLeft);
    c.read(scenesProvider.notifier).close();
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('Exportar: Esc waits for a running export; Ctrl+R and letters played as notes', (t) async {
    await start(t);
    c.read(windowManagerProvider.notifier).open(WindowKind.pianoRoll);
    await t.pump(const Duration(milliseconds: 500));
    focus('pianoRoll');
    await t.pump();
    c.read(typingPianoProvider.notifier).toggle();
    c.read(stepEditProvider.notifier).toggle();
    await press(t, _L.keyR, mod: _L.controlLeft);
    bool isOpen() => c.read(windowManagerProvider).any((w) => w.kind == WindowKind.export);
    expect(isOpen(), isTrue);
    await press(t, _L.keyZ); // step edit would write it, unseen
    expect(fake.calls.where((x) => x.startsWith('liveNoteOn')), isEmpty);
    await t.tap(find.byKey(const Key('export-go')));
    await t.pump();
    await t.pump();
    expect(c.read(exportProvider).running, isTrue);
    await press(t, _L.escape);
    await press(t, _L.keyR, mod: _L.controlLeft);
    expect(isOpen(), isTrue);
    expect(fake.exportStarts, hasLength(1));
    await t.tap(find.byKey(const Key('export-cancel')));
    await t.pump(const Duration(seconds: 1));
    await press(t, _L.escape);
    await t.pump(const Duration(milliseconds: 300));
    expect(isOpen(), isFalse);
    expect(focused(), 'pianoRoll');
    await t.pump(const Duration(seconds: 20));
  });
}
