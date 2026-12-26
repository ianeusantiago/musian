import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/automation.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/controller_links.dart';
import 'package:musian/state/effects.dart' show kVisTime;
import 'package:musian/state/midi_input.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/recording.dart';
import 'package:musian/state/typing_piano.dart';
import 'package:musian/state/visuals.dart';
import 'package:musian/theme/musian_theme.dart';
import 'package:musian/theme/settings.dart';
import 'package:musian/ui/fx/fx_knob.dart';
import 'package:musian/ui/settings/settings_window.dart';
import 'package:musian/ui/visuals/scenes.dart' show loadLiquid;
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';
import 'visuals_signal.dart';

/// Pictures of the whole app with everything on, in both themes, written to the
/// folder APP_SHOTS names. Without it only that nothing overflows or throws is
/// checked.
void main() {
  final dir = Platform.environment['APP_SHOTS'];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestFonts();
    await loadLiquid();
  });

  for (final theme in MusianThemeId.values) {
    testWidgets('the whole app, ${theme.name}', (t) async {
      debugDisableShadows = false;
      try {
        final fake = FakeEngine()
          ..midiDevices = [(id: 'keys', name: 'Teclado de 49 teclas'), (id: 'pads', name: 'Pads')]
          ..midiBusy.add('pads');
        final c = ProviderContainer(overrides: [engineProvider.overrideWithValue(fake)]);
        addTearDown(c.dispose);
        const size = Size(1920, 1080);
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final key = GlobalKey();
        await t.pumpWidget(
            RepaintBoundary(key: key, child: UncontrolledProviderScope(container: c, child: const MusianApp())));

        Future<void> settle() async {
          for (var i = 0; i < 24; i++) {
            fake.feedScope(song(i * 800, 800));
            await t.pump(const Duration(milliseconds: 33));
          }
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60))); // images and shader
          await t.pump(const Duration(milliseconds: 16));
        }

        Future<void> shot(String name) async {
          await settle();
          expect(t.takeException(), isNull, reason: name);
          if (dir == null) return;
          await t.runAsync(() async {
            final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
            final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
            File('$dir/$name-${theme.name}.png')
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(png.buffer.asUint8List());
            image.dispose();
          });
        }

        final rack = c.read(channelRackProvider.notifier), mixer = c.read(mixerProvider.notifier);
        final wm = c.read(windowManagerProvider.notifier), project = c.read(projectProvider.notifier);
        c.read(settingsProvider.notifier).setTheme(theme);
        final lead = rack.addSynth(), bass = rack.addSynth();
        for (final (id, base, n) in [(lead, 64, 12), (bass, 40, 6)]) {
          rack.commitNotes(id, const [], [
            for (var i = 0; i < n; i++)
              NoteModel(id: newNoteId(), start: i * (384 ~/ n), length: 260 ~/ n, pitch: base + const [0, 3, 7, 10, 12, 7][i % 6]),
          ], label: 'Edit notes');
        }
        c.read(selectedChannelProvider.notifier).select(lead);
        mixer
          ..setFx(2, 3, 17)
          ..setFx(2, 1, 3)
          ..rename(1, 'Voz')
          ..rename(2, 'Master de grupo');
        c.read(midiInputsProvider.notifier).start();
        await t.pump(const Duration(milliseconds: 1600));
        final links = c.read(controllerLinksProvider.notifier);
        void cc(int n, double v) {
          fake.midiQueue.add(MidiEvent(type: MidiEventType.controller, device: 1, data: n, value: v));
          c.read(midiInputsProvider.notifier).poll();
        }

        for (final (i, target, name) in [
          (21, const AutoTarget(kAutoMasterVolume), 'Volume (Principal)'),
          (22, const AutoTarget(kAutoInsertVolume, 1), 'Volume (Voz)'),
          (23, const AutoTarget(kAutoFxParam, 2, 3, kVisTime), 'Tempo (Visualizador)'),
        ]) {
          links.learn(target, name);
          cc(i, .5);
        }
        wm
          ..open(WindowKind.channelRack)
          ..open(WindowKind.mixer)
          ..open(WindowKind.pianoRoll)
          ..openEffect(2, 3, size: const Size(640, 400))
          ..open(WindowKind.clock)
          ..open(WindowKind.performance);
        await t.pump(const Duration(milliseconds: 500));
        void place(WindowKind k, Offset at) {
          final r = c.read(windowManagerProvider).firstWhere((w) => w.kind == k).rect;
          wm.move(k, at - r.topLeft, size);
        }

        place(WindowKind.channelRack, const Offset(10, 10));
        place(WindowKind.mixer, const Offset(20, 520));
        place(WindowKind.pianoRoll, const Offset(560, 40));
        place(WindowKind.effect, const Offset(960, 470));
        place(WindowKind.clock, const Offset(1240, 20));
        place(WindowKind.performance, const Offset(1240, 200));
        fake
          ..peak = (.9, .8)
          ..loudnessValue = (
            live: true, momentary: -13.8, shortTerm: -14.6, integrated: -14.9, truePeak: -.7, //
            peakL: -1.1, peakR: -1.4, rmsL: -15.2, rmsR: -15.6,
          )
          ..cpuLoadValue = (average: .31, peak: .47, lateBlocks: 2)
          ..cpuItemsValue = [
            (kind: LoadKind.insert, id: 2, slot: -1, load: .142),
            (kind: LoadKind.effect, id: 2, slot: 1, load: .104),
            (kind: LoadKind.channel, id: lead, slot: -1, load: .081),
          ];
        c.read(typingPianoProvider.notifier).toggle();
        c.read(recordingProvider.notifier)
          ..toggleCountIn()
          ..toggleRecord();
        project.togglePlay();
        fake.recordStateValue = 2;
        await shot('tudo');

        await t.tap(find.text('Ferramentas').first);
        await shot('menu-ferramentas');
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.tap(find.byKey(const Key('record')), buttons: kSecondaryButton);
        await shot('menu-gravar');
        await t.tapAt(const Offset(1150, 20)); // a click outside closes it
        await settle();
        wm.focus(WindowKind.effect);
        await settle();
        await t.tap(find.byType(FxParamKnob).first, buttons: kSecondaryButton);
        await shot('menu-vincular');
        await t.tapAt(const Offset(1150, 20));
        openSettings(wm, c.read(settingsTabProvider.notifier), 'midi');
        await shot('configuracoes-midi');
        wm.close(WindowKind.settings);
        c.read(scenesProvider.notifier).open(0);
        await shot('cenas');
        c.read(scenesProvider.notifier).close();
        c.read(typingPianoProvider.notifier).toggle();
        fake.recordStateValue = 3;
        project.togglePlay();
        await t.pumpWidget(const SizedBox());
        c.dispose();
        await t.pump(const Duration(seconds: 20));
      } finally {
        debugDisableShadows = true;
      }
    });
  }
}
