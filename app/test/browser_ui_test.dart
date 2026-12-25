import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Tooltip;
import 'package:musian/engine/engine_api.dart';
import 'package:musian/main.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/browser_drag.dart';
import 'package:musian/state/channel_rack.dart';
import 'package:musian/state/file_search.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/history.dart';
import 'package:musian/state/instruments.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/notes.dart';
import 'package:musian/state/plugin_catalog.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sample_preview.dart';
import 'package:musian/ui/browser/browser_panel.dart';
import 'package:musian/ui/browser/browser_tree.dart';
import 'package:musian/ui/browser/plugin_picker.dart';
import 'package:musian/ui/mixer/slot_menu.dart' show fxSlotDragProvider;
import 'package:musian/ui/playlist/clip_view.dart' show kLaneLabelWidth;
import 'package:musian/ui/playlist/grid.dart' show kLaneHeight;
import 'package:musian/ui/windows/window_manager.dart';

import 'browser_test.dart' show FakeSearch, entry;
import 'fake_engine.dart';

const _kick = 'C:/packs/kick.wav', _snare = 'C:/packs/snare.wav';

class Bench {
  Bench(this.tester);
  final WidgetTester tester;
  final fake = FakeEngine();
  final search = FakeSearch();
  final revealed = <String>[];
  final loaded = <Object>[];
  int asked = 0;
  late final ProviderContainer c;

  Future<void> start() async {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      fileSearchProvider.overrideWithValue(search),
      audioPickerProvider.overrideWithValue(() async => '/picked.wav'),
      folderPickerProvider.overrideWithValue(() async {
        asked++;
        return 'C:/packs';
      }),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
      revealFileProvider.overrideWithValue(revealed.add),
      presetLoaderProvider.overrideWithValue((path, {insert, slot, channel}) async {
        loaded.add((path, insert, slot, channel));
        return 'carregado';
      }),
      folderReaderProvider.overrideWithValue((path) async => (
            entries: [
              entry(_kick),
              entry(_snare),
              entry('C:/packs/tema.mid'),
              entry('C:/x/Presets/Efeitos/Sala.musianpreset'),
              entry('C:/x/Presets/Instrumentos/Baixo.musianpreset'),
              entry('C:/x/Presets/Mixer/Insert/Voz.musianpreset'),
            ],
            failed: false,
          )),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
    await c.read(browserProvider.notifier).addPack();
    await tester.pump();
  }

  Finder row(String text) => find.descendant(of: find.byKey(const Key('browserTree')), matching: find.text(text));
  int get depth => c.read(historyProvider.notifier).depth;
  List<TrackModel> get tracks => c.read(projectProvider).tracks;
  List<ChannelModel> get rack => c.read(channelRackProvider);

  Future<void> drag(Finder from, Offset to) async {
    final g = await tester.startGesture(tester.getCenter(from), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(20, 0));
    await tester.pump();
    await g.moveTo(to);
    await tester.pump();
    await g.up();
    await tester.pump();
    await tester.pump();
  }

  /// A place in the lanes: row and px from the start.
  Offset lane(int row, double px) =>
      tester.getTopLeft(find.byKey(const Key('playlistDrop'))) +
      Offset(kLaneLabelWidth + px, row * kLaneHeight + kLaneHeight / 2);

  Future<void> key(LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pump();
  }
}

/// The tree goes before the container; tap and hint timers run out.
void ui(String name, Future<void> Function(WidgetTester) body) => testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

void main() {
  Future<Bench> bench(WidgetTester tester) async {
    final b = Bench(tester);
    await b.start();
    return b;
  }

  ui('a click plays and shows, never adds; a second stops', (tester) async {
    final b = await bench(tester);
    b.fake.overview = FileOverview(peaks: Float32List(8), rate: 44100, channels: 1, frames: 44100);
    await tester.tap(b.row('kick.wav'));
    await tester.pump(); // at once
    expect(b.fake.filePreview, _kick);
    expect((b.tracks.length, b.rack.length, b.depth), (0, 0, 0));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('0:01,00  ·  44,1 kHz  ·  mono'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(b.row('kick.wav'));
    await tester.pump();
    expect(b.fake.filePreview, isNull);
  });

  ui('switch off: a click only shows; the waveform still plays', (tester) async {
    final b = await bench(tester);
    await tester.tap(find.byKey(const Key('previewOnClick')));
    await tester.tap(b.row('kick.wav'));
    await tester.pump();
    expect(b.fake.filePreviews, isEmpty);
    expect(b.fake.overviews, [_kick]);
    await tester.tap(find.byKey(const Key('previewWave')));
    await tester.pump();
    expect(b.fake.filePreview, _kick);
    b.fake.filePreviewPosition = -1; // the end
    await tester.pumpAndSettle();
    expect(b.c.read(samplePreviewProvider).playing, isFalse);
  });

  ui('double click and Enter add to the rack, one step each', (tester) async {
    final b = await bench(tester);
    await tester.tap(b.row('kick.wav'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(b.row('kick.wav'));
    await tester.pump();
    await tester.pump();
    expect(b.rack.single.path, _kick);
    expect(b.depth, 1);
    await b.key(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(b.rack, hasLength(2));
    expect(b.depth, 2);
    b.fake.failures[_snare] = -3;
    b.fake.filePreviewPosition = -1;
    await b.key(LogicalKeyboardKey.arrowDown);
    await b.key(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(b.c.read(hintProvider), 'Não foi possível abrir este arquivo');
    expect(b.depth, 2);
  });

  ui('a double click on a folder opens it; on Adicionar pasta it asks once', (tester) async {
    final b = await bench(tester);
    Future<void> twice(String name) async {
      await tester.tap(b.row(name));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(b.row(name));
      await tester.pumpAndSettle();
    }

    await twice('Plugins');
    expect(b.row('Instrumentos'), findsOneWidget);
    b.asked = 0;
    await twice('Adicionar pasta…');
    expect(b.asked, 1);
  });

  ui('page keys with nothing to show', (tester) async {
    final b = await bench(tester);
    await tester.tap(b.row('Plugins'));
    b.c.read(browserProvider.notifier)
      ..toggleFavorite('plugin:gone')
      ..setTab(BrowserTab.favorites);
    await tester.pump();
    await b.key(LogicalKeyboardKey.pageDown);
    await b.key(LogicalKeyboardKey.pageUp);
    expect(tester.takeException(), isNull);
  });

  ui('keyboard: arrows play, letters jump, left and right fold, Esc stops', (tester) async {
    final b = await bench(tester);
    await tester.tap(b.row('kick.wav'));
    await b.key(LogicalKeyboardKey.arrowDown);
    expect(b.fake.filePreview, _snare);
    await b.key(LogicalKeyboardKey.keyK);
    expect(b.fake.filePreview, _kick);
    await b.key(LogicalKeyboardKey.escape);
    expect(b.fake.filePreview, isNull);
    await b.key(LogicalKeyboardKey.arrowLeft); // to the folder
    await b.key(LogicalKeyboardKey.arrowLeft); // closes it
    expect(b.row('kick.wav'), findsNothing);
    await b.key(LogicalKeyboardKey.arrowRight);
    expect(b.row('kick.wav'), findsOneWidget);
    await b.key(LogicalKeyboardKey.keyL); // not PAT/SONG
    expect(b.c.read(projectProvider).songMode, const ProjectModel().songMode);
  });

  ui('drop in the Playlist: the track and the place under the mouse, one step', (tester) async {
    final b = await bench(tester);
    await b.drag(b.row('kick.wav'), b.lane(2, 70)); // 32 px a beat: snaps down to beat 2
    expect(b.tracks, hasLength(3));
    expect(b.tracks[2].clips.single.info.startFrame, 48000);
    expect(b.depth, 1);
    expect(b.fake.filePreviews, isEmpty); // a drag is not a click
    // Over a clip, and while it plays.
    b.c.read(projectProvider.notifier).togglePlay();
    await tester.pump();
    await b.drag(b.row('snare.wav'), b.lane(2, 70));
    expect(b.tracks[2].clips, hasLength(2));
    b.c.read(projectProvider.notifier).togglePlay();
    await tester.pump();
    await b.c.read(historyProvider.notifier).goTo(0);
    expect(b.tracks.expand((t) => t.clips), isEmpty);
  });

  ui('drop on a locked track, outside, or where a window covers: nothing', (tester) async {
    final b = await bench(tester);
    final project = b.c.read(projectProvider.notifier);
    final t = project.ensureTrack(0);
    project.applyTrackProps(t, (colorIndex: 0, locked: true, group: 0, collapsed: false));
    await tester.pump();
    await b.drag(b.row('kick.wav'), b.lane(0, 70));
    expect(b.c.read(hintProvider), contains('travada'));
    await b.drag(b.row('kick.wav'), const Offset(600, 10)); // the menu bar
    await b.drag(b.row('kick.wav'), tester.getCenter(b.row('Presets')));
    b.c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    await tester.pumpAndSettle();
    await b.drag(b.row('kick.wav'), tester.getRect(find.byKey(const Key('fxDrop3'))).center);
    await b.drag(b.row('kick.wav'), tester.getTopLeft(find.text('Mixer').last) + const Offset(20, 4));
    expect(project.allClips, isEmpty);
    expect((b.rack.length, b.depth), (0, 0));
  });

  ui('drop on the rack adds; on a sampler row replaces; a synth row adds', (tester) async {
    final b = await bench(tester);
    b.c.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
    await tester.pumpAndSettle();
    final rack = find.byKey(const Key('channelRack'));
    await b.drag(b.row('kick.wav'), tester.getBottomLeft(rack) + const Offset(60, -8));
    expect(b.rack.single.path, _kick);
    await b.drag(b.row('snare.wav'), tester.getCenter(find.byKey(const Key('chName0'))));
    expect(b.rack.single.path, _snare);
    expect(b.depth, 2);
    b.c.read(channelRackProvider.notifier).addSynth();
    await tester.pump();
    await b.drag(b.row('kick.wav'), tester.getCenter(find.byKey(const Key('chName1'))));
    expect(b.rack.map((x) => x.path), [_snare, '', _kick]);
    await b.drag(b.row('Baixo'), tester.getCenter(find.byKey(const Key('chName0'))));
    expect(b.loaded, [('C:/x/Presets/Instrumentos/Baixo.musianpreset', null, null, b.rack[0].id)]);
  });

  ui('an instrument on a row replaces the one there and keeps the notes; on a layer or the same one it does not', (tester) async {
    final b = await bench(tester);
    final rack = b.c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack.applyNotes(id, [const NoteModel(id: 1, start: 0, length: 24, pitch: 60)]);
    b.c.read(windowManagerProvider.notifier)
      ..openSynth(id)
      ..open(WindowKind.channelRack);
    b.c.read(browserProvider.notifier)
      ..setTab(BrowserTab.plugins)
      ..setOpen(b.c.read(browserRowsProvider).firstWhere((r) => r.name == 'Instrumentos'), true);
    await tester.pumpAndSettle();
    Offset at(int i) => tester.getCenter(find.byKey(Key('chName$i')));
    await b.drag(b.row('Tri Osc'), at(0));
    await tester.pumpAndSettle();
    expect((b.rack.single.instrumentType, b.rack.single.notes.length, b.depth), ('triosc', 1, 1));
    // The window open on the channel follows.
    final wm = b.c.read(windowManagerProvider.notifier);
    expect((wm.synthTarget, wm.instrumentTarget), (null, b.rack.single.id));
    wm.close(WindowKind.instrument);
    await tester.pumpAndSettle();
    await b.drag(b.row('Tri Osc'), at(0));
    expect((b.rack.length, b.depth), (1, 1));
    await b.drag(b.row('Musian Synth'), at(0));
    expect((b.rack.single.isSynth, b.depth), (true, 2));
    rack.addLayer();
    await tester.pump();
    final d = b.depth;
    await b.drag(b.row('Musian Kick'), at(1));
    expect((b.rack.length, b.rack[1].isLayer, b.rack[2].instrumentType, b.depth), (3, true, 'kick', d + 1));
    await b.drag(b.row('Layer'), at(0)); // cannot take a channel's place: a new one
    expect((b.rack.length, b.rack[0].isSynth), (4, true));
  });

  ui('samples drop on pads and on their sample slots', (tester) async {
    final b = await bench(tester);
    final id = instrumentOfType(kDrumPadsType)!.add(b.c.read(channelRackProvider.notifier));
    b.c.read(windowManagerProvider.notifier).openInstrument(id, const Size(760, 500));
    await tester.pumpAndSettle();
    PadModel pad(int i) => b.rack.single.pads[i];
    await b.drag(b.row('kick.wav'), tester.getCenter(find.byKey(const Key('pad5'))));
    await tester.pumpAndSettle();
    expect(pad(5).layers[0]!.path, _kick);
    await b.drag(b.row('snare.wav'), tester.getCenter(find.byKey(const Key('padLayer2'))));
    await tester.pumpAndSettle();
    expect(pad(5).layers[2]!.path, _snare);
    final d = b.depth;
    await b.drag(b.row('Baixo'), tester.getCenter(find.byKey(const Key('pad5'))));
    expect(b.depth, d);
    expect(b.loaded, isEmpty);
  });

  ui('drop on a Mixer slot: effects and their presets only', (tester) async {
    final b = await bench(tester);
    b.c.read(selectedInsertProvider.notifier).select(5);
    b.c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    b.c.read(browserProvider.notifier).setQuery('reverb');
    await tester.pumpAndSettle();
    Offset slot(int k) => tester.getCenter(find.byKey(Key('fxDrop$k')));
    await b.drag(b.row('Reverb'), slot(1));
    expect(b.c.read(mixerProvider)[5].slots[1].type, 3);
    expect(b.depth, 1);
    b.c.read(browserProvider.notifier).setQuery('layer');
    await tester.pump();
    await b.drag(b.row('Layer'), slot(0));
    expect(b.c.read(mixerProvider)[5].slots[0].isEmpty, isTrue);
    b.c.read(browserProvider.notifier).setQuery('');
    await tester.pump();
    await b.drag(b.row('Sala'), slot(2));
    expect(b.loaded, [('C:/x/Presets/Efeitos/Sala.musianpreset', 5, 2, null)]);
    await b.drag(b.row('Baixo'), slot(2));
    expect(b.loaded, hasLength(1));
  });

  ui('drop on a Mixer strip, docked or not: track presets, effects and their presets', (tester) async {
    final b = await bench(tester);
    final mx = b.c.read(mixerProvider.notifier);
    mx.setDock(9, InsertDock.right);
    b.c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    await tester.pumpAndSettle();
    final d0 = b.depth;
    Offset strip(int i) => tester.getCenter(find.byKey(Key('mixStrip$i')));
    const voz = 'C:/x/Presets/Mixer/Insert/Voz.musianpreset';
    await b.drag(b.row('Voz'), strip(2));
    expect(b.loaded, [(voz, 2, null, null)]);
    expect(b.c.read(selectedInsertProvider), 2);
    expect(b.c.read(hintProvider), 'carregado');
    await b.drag(b.row('Voz'), strip(9));
    await b.drag(b.row('Voz'), strip(0));
    await b.drag(b.row('Sala'), strip(1));
    expect(b.loaded.skip(1), [
      (voz, 9, null, null),
      (voz, 0, null, null),
      ('C:/x/Presets/Efeitos/Sala.musianpreset', 1, null, null),
    ]);
    await b.drag(b.row('Baixo'), strip(1));
    await b.drag(b.row('kick.wav'), strip(1));
    expect(b.loaded, hasLength(4));
    expect(b.depth, d0);
    // A strip that was not built until the Mixer scrolled to it.
    expect(find.byKey(const Key('mixStrip40')), findsNothing);
    b.c.read(selectedInsertProvider.notifier).select(40);
    await tester.pumpAndSettle();
    await b.drag(b.row('Voz'), strip(40));
    expect(b.loaded.last, (voz, 40, null, null));
    b.c.read(browserProvider.notifier).setQuery('reverb');
    await tester.pump();
    await b.drag(b.row('Reverb'), strip(40));
    expect(b.c.read(mixerProvider)[40].slots[0].type, 3);
    expect(b.depth, d0 + 1);
  });

  ui('a preset dragged over the slots never moves them', (tester) async {
    final b = await bench(tester);
    final mx = b.c.read(mixerProvider.notifier);
    b.c.read(selectedInsertProvider.notifier).select(5);
    mx.setFx(5, 0, 1);
    mx.setFx(5, 1, 2);
    b.c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    await tester.pumpAndSettle();
    final d0 = b.depth;
    Offset slot(int k) => tester.getCenter(find.byKey(Key('fxDrop$k')));
    final g = await tester.startGesture(tester.getCenter(b.row('Sala')), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(20, 0));
    for (final k in [0, 1, 3, 1, 0]) {
      await g.moveTo(slot(k));
      await tester.pump();
      expect(b.c.read(fxSlotDragProvider), isNull);
    }
    await g.up();
    await tester.pump();
    expect(b.loaded, [('C:/x/Presets/Efeitos/Sala.musianpreset', 5, 0, null)]);
    expect(b.c.read(mixerProvider)[5].slots.take(2).map((s) => s.type), [1, 2]);
    expect(b.depth, d0);
  });

  ui('a row that goes away during its drag still drops', (tester) async {
    final b = await bench(tester);
    final g = await tester.startGesture(tester.getCenter(b.row('kick.wav')), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(20, 0));
    await tester.pump();
    b.c.read(browserProvider.notifier).setTab(BrowserTab.project);
    await tester.pump();
    await g.moveTo(b.lane(0, 0));
    await tester.pump();
    await g.up();
    await tester.pump();
    await tester.pump();
    expect(b.tracks.single.clips, hasLength(1));
    // The window loses the mouse: no edit.
    b.c.read(browserProvider.notifier).setTab(BrowserTab.all);
    await tester.pump();
    final h = await tester.startGesture(tester.getCenter(b.row('kick.wav')), kind: PointerDeviceKind.mouse);
    await h.moveTo(b.lane(1, 0));
    await tester.pump();
    await h.cancel();
    await tester.pump();
    expect(b.depth, 1);
  });

  ui('right-click menu', (tester) async {
    final b = await bench(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (m) async {
      if (m.method == 'Clipboard.setData') copied = (m.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> pick(String item) async {
      await tester.tap(b.row('kick.wav'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, item));
      await tester.pump();
      await tester.pump();
    }

    await pick('Copiar caminho');
    expect(copied, _kick);
    await pick('Mostrar no Explorer');
    expect(b.revealed, [_kick]);
    await pick('Favorito');
    expect(b.c.read(browserFavoritesProvider), {_kick});
    await pick('Adicionar à Playlist');
    await pick('Adicionar à Playlist');
    expect(b.tracks, hasLength(2));
    await pick('Adicionar ao Channel Rack');
    expect(b.rack, hasLength(1));
    expect(b.depth, 3);
    b.c.read(windowManagerProvider.notifier).close(WindowKind.channelRack);
    await pick('Tags…');
    await tester.enterText(find.byKey(const Key('tagsField')), 'grave, 808');
    await tester.tap(find.text('Salvar').last);
    await tester.pumpAndSettle();
    expect(b.c.read(browserTagsProvider), {_kick: ['grave', '808']});
    await pick('Ouvir');
    expect(b.fake.filePreview, _kick);
  });

  ui('double click, Enter and "Abrir" on an instrument channel open its window', (tester) async {
    final b = await bench(tester);
    final rack = b.c.read(channelRackProvider.notifier), wm = b.c.read(windowManagerProvider.notifier);
    final ids = [for (final s in kInstruments) s.add(rack)];
    b.c.read(browserProvider.notifier).setTab(BrowserTab.project);
    await tester.pump();
    await tester.tap(b.row('Canais'));
    await tester.pump(const Duration(seconds: 1));
    for (final (i, s) in kInstruments.indexed) {
      Future<void> opened(String how) async {
        await tester.pump();
        expect(wm.instrumentTarget, ids[i], reason: '${s.name}: $how');
        expect(b.c.read(selectedChannelProvider), ids[i]);
        wm.close(WindowKind.instrument);
        await tester.pump(const Duration(seconds: 1));
      }

      await tester.tap(b.row(s.name));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(b.row(s.name));
      await opened('double click');
      await b.key(LogicalKeyboardKey.enter);
      await opened('Enter');
      await tester.tap(b.row(s.name), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'Abrir'));
      await opened('Abrir');
    }
  });

  ui('a click in the history goes there', (tester) async {
    final b = await bench(tester);
    final rack = b.c.read(channelRackProvider.notifier);
    final id = rack.addSynth();
    rack
      ..setVolume(id, .1)
      ..setVolume(id, .2);
    b.c.read(browserProvider.notifier).setTab(BrowserTab.project);
    await tester.pump();
    await tester.tap(b.row('Histórico'));
    await tester.pump();
    await tester.tap(b.row('Início'));
    await tester.pump();
    expect(b.depth, 0);
    await tester.tap(b.row('Volume do canal').last);
    await tester.pump();
    expect(b.depth, 2);
  });

  ui('search field: typing never reaches the shell; Esc clears', (tester) async {
    final b = await bench(tester);
    await b.c.read(projectProvider.notifier).addFileAt(_kick, lane: 0, frame: 0);
    final field = find.byKey(const Key('browserSearch'));
    await tester.tap(field);
    await tester.enterText(field, 'comp');
    await tester.pump();
    expect(b.row('Compressor'), findsOneWidget);
    final tool = b.c.read(projectProvider).songMode;
    await b.key(LogicalKeyboardKey.keyL);
    await b.key(LogicalKeyboardKey.delete);
    expect(b.c.read(projectProvider).songMode, tool);
    expect(b.c.read(projectProvider.notifier).allClips, hasLength(1));
    await b.key(LogicalKeyboardKey.escape);
    expect(b.row('Packs'), findsOneWidget);
    expect(b.c.read(browserProvider).query, '');
    // A click elsewhere gives the shell its keys back.
    await tester.tapAt(const Offset(1300, 14), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await b.key(LogicalKeyboardKey.keyL);
    expect(b.c.read(projectProvider).songMode, !tool);
  });

  ui('width and Alt+F8 are remembered; hiding stops the sound', (tester) async {
    final b = await bench(tester);
    final panel = find.byKey(const Key('browser'));
    expect(tester.getSize(panel).width, kBrowserWidth);
    await tester.drag(find.byKey(const Key('browserEdge')), const Offset(90, 0), kind: PointerDeviceKind.mouse);
    await tester.pump();
    final wide = tester.getSize(panel).width;
    expect(wide, greaterThan(kBrowserWidth + 60));
    expect(b.c.read(appSettingsProvider).get('browser', 'width', 0.0), wide);
    await tester.drag(find.byKey(const Key('browserEdge')), const Offset(-900, 0), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(tester.getSize(panel).width, kBrowserMinWidth);
    await tester.tap(b.row('kick.wav'));
    await tester.pump();
    Future<void> altF8() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      await tester.pump();
    }

    await altF8();
    expect(panel, findsNothing);
    expect(b.fake.filePreview, isNull);
    expect(b.c.read(appSettingsProvider).get('browser', 'visible', true), isFalse);
    expect(b.c.read(pluginPickerProvider), isFalse);
    await altF8();
    expect(panel, findsOneWidget);
    await b.key(LogicalKeyboardKey.home); // has the keyboard
    expect(b.c.read(browserSelectionProvider), 'project');
  });

  ui('50,000 rows build only what shows', (tester) async {
    final b = await bench(tester);
    b.c.updateOverrides([
      engineProvider.overrideWithValue(b.fake),
      fileSearchProvider.overrideWithValue(b.search),
      audioPickerProvider.overrideWithValue(() async => null),
      folderPickerProvider.overrideWithValue(() async => null),
      documentsRootProvider.overrideWithValue(() => Completer<Never>().future),
      appDataRootProvider.overrideWithValue(() => Completer<Never>().future),
      revealFileProvider.overrideWithValue((_) {}),
      presetLoaderProvider.overrideWithValue((path, {insert, slot, channel}) async => ''),
      folderReaderProvider.overrideWithValue((path) async =>
          (entries: [for (var i = 0; i < 50000; i++) entry('C:/packs/s$i.wav')], failed: false)),
    ]);
    await b.c.read(browserProvider.notifier).readPath('C:/packs');
    await tester.pump();
    expect(b.c.read(browserRowsProvider).length, greaterThan(50000));
    expect(find.byType(BrowserTree), findsOneWidget);
    expect(find.descendant(of: find.byType(BrowserTree), matching: find.byType(RichText)).evaluate().length,
        lessThan(400));
    await tester.tap(b.row('s0.wav'));
    await b.key(LogicalKeyboardKey.end);
    await tester.pump();
    expect(b.row('Cópias automáticas'), findsOneWidget);
  });

  test('plugin entries keep their stored ids', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(pluginCatalogProvider).take(7).map((e) => e.id),
        ['inst.sampler', 'inst.synth', 'inst.layer', 'inst.kick', 'inst.triosc', 'inst.drumpads', 'fx.1']);
  });
}
