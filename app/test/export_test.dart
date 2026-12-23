import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/main.dart';
import 'package:musian/state/export.dart';
import 'package:musian/state/hint.dart';
import 'package:musian/state/mixer.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/ui/windows/window_manager.dart';

import 'fake_engine.dart';

class _Env {
  _Env() {
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(fake),
      audioPickerProvider.overrideWithValue(() async => 'C:/s/kick.wav'),
      exportSavePickerProvider.overrideWithValue((name) {
        suggested.add(name);
        return picker?.future ?? Future.value(pickPath);
      }),
    ]);
  }
  final fake = FakeEngine();
  final suggested = <String>[];
  String? pickPath = 'C:/out/song.wav';
  Completer<String?>? picker;
  late final ProviderContainer c;
}

Future<void> _pump(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
  await tester.pump();
}

Future<void> _ctrlR(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

bool _open(ProviderContainer c) =>
    c.read(windowManagerProvider).any((w) => w.kind == WindowKind.export);

Future<void> _start(WidgetTester tester, _Env env) async {
  await _ctrlR(tester);
  await tester.tap(find.byKey(const Key('export-go')));
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('Ctrl+R opens the Export window with defaults (empty Playlist → Pattern)',
      (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _ctrlR(tester);
    expect(_open(env.c), isTrue);
    expect(find.byKey(const Key('exportWindow')), findsOneWidget);
    final o = env.c.read(exportProvider.notifier).effectiveOptions;
    expect(o.format, ExportFormat.pcm16);
    expect(o.stereo, isTrue);
    expect(o.range, ExportRange.pattern);
    expect(o.tail, ExportTail.leave);
    expect(o.split, isFalse);
  });

  testWidgets('range defaults to Música when the Playlist has clips', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await env.c.read(projectProvider.notifier).importAudio();
    await tester.pump();
    expect(env.c.read(exportProvider.notifier).effectiveOptions.range, ExportRange.song);
  });

  testWidgets('Arquivo → Exportar… opens the window', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await tester.tap(find.text('Arquivo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exportar…'));
    await tester.pumpAndSettle();
    expect(_open(env.c), isTrue);
  });

  testWidgets('Exportar picks <project>.wav and starts with the chosen options', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    env.c.read(mixerProvider.notifier).applyRename(3, 'Bass');
    await _pump(tester, env.c);
    await _ctrlR(tester);
    await tester.tap(find.byKey(const Key('export-format-24')));
    await tester.tap(find.byKey(const Key('export-mono')));
    await tester.tap(find.byKey(const Key('export-tail-cut')));
    await tester.tap(find.byKey(const Key('export-split')));
    await tester.tap(find.byKey(const Key('export-range-song')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('export-go')));
    await tester.pump();
    await tester.pump();
    expect(env.suggested.single, 'Sem título.wav');
    final s = env.fake.exportStarts.single;
    expect(s, (path: 'C:/out/song.wav', format: 1, channels: 1, range: 0, tail: 1, split: true));
    expect(env.fake.exportInsertNames[3], 'Bass');
    expect(env.fake.exportInsertNames[1], 'Insert 1');
    expect(env.fake.exportInsertNames.length, 64);
    expect(env.c.read(exportProvider).phase, ExportPhase.running);
  });

  testWidgets('cancelled picker does not start', (tester) async {
    final env = _Env()..pickPath = null;
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    expect(env.fake.exportStarts, isEmpty);
    expect(env.c.read(exportProvider).phase, ExportPhase.idle);
  });

  testWidgets('progress follows the engine; success hint names the file', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.fake.exportProgressValue = 0.4;
    await tester.pump(const Duration(milliseconds: 100));
    expect(env.c.read(exportProvider).progress, closeTo(0.4, 1e-6));
    expect(find.text('40%'), findsOneWidget);
    env.fake
      ..exportProgressValue = 1
      ..exportStateValue = 2
      ..exportFileList = ['C:/out/song.wav'];
    await tester.pump(const Duration(milliseconds: 100));
    expect(env.c.read(exportProvider).phase, ExportPhase.done);
    expect(env.c.read(hintProvider), 'Exportado: song.wav');
  });

  testWidgets('split success hint counts files', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.fake
      ..exportStateValue = 2
      ..exportFileList = ['C:/out/song_Master.wav', 'C:/out/song_Bass.wav', 'C:/out/song_Kick.wav'];
    await tester.pump(const Duration(milliseconds: 100));
    expect(env.c.read(hintProvider), 'Exportado: 3 arquivos');
  });

  testWidgets('Cancel calls export_cancel and shows Exportação cancelada', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    await tester.tap(find.byKey(const Key('export-cancel')));
    await tester.pump();
    expect(env.fake.exportCancels, 1);
    expect(env.c.read(exportProvider).phase, ExportPhase.cancelled);
    expect(env.c.read(hintProvider), 'Exportação cancelada');
  });

  testWidgets('cancel after the render finished reports done', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.fake
      ..cancelEndsDone = true
      ..exportFileList = ['C:/out/song.wav'];
    await tester.tap(find.byKey(const Key('export-cancel')));
    await tester.pump();
    expect(env.c.read(exportProvider).phase, ExportPhase.done);
    expect(env.c.read(hintProvider), 'Exportado: song.wav');
  });

  testWidgets('error state shows a hint', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.fake.exportStateValue = 4;
    await tester.pump(const Duration(milliseconds: 100));
    expect(env.c.read(exportProvider).phase, ExportPhase.error);
    expect(env.c.read(hintProvider), 'Não foi possível exportar');
  });

  testWidgets('start refusal shows a hint', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    env.fake.exportStartResult = -3;
    await _pump(tester, env.c);
    await _start(tester, env);
    expect(env.c.read(exportProvider).phase, ExportPhase.error);
    expect(env.c.read(hintProvider), 'Pasta de destino inválida');
  });

  testWidgets('controls are disabled while running; edit shortcuts are ignored', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    await tester.tap(find.byKey(const Key('export-format-32')));
    await tester.tap(find.byKey(const Key('export-close')));
    await tester.tap(find.byKey(const Key('export-go')));
    await tester.pump();
    expect(env.c.read(exportProvider.notifier).effectiveOptions.format, ExportFormat.pcm16);
    expect(_open(env.c), isTrue);
    expect(env.fake.exportStarts.length, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(env.fake.playing, isFalse);
  });

  testWidgets('options are remembered when reopened', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _ctrlR(tester);
    await tester.tap(find.byKey(const Key('export-format-32')));
    await tester.tap(find.byKey(const Key('export-split')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('export-close')));
    await tester.pump();
    expect(_open(env.c), isFalse);
    await _ctrlR(tester);
    final o = env.c.read(exportProvider.notifier).effectiveOptions;
    expect(o.format, ExportFormat.float32);
    expect(o.split, isTrue);
  });

  testWidgets('Ctrl+R while exporting keeps the window and the job', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.c.read(windowManagerProvider.notifier).open(WindowKind.mixer);
    await tester.pump();
    await _ctrlR(tester);
    expect(env.c.read(windowManagerProvider).last.kind, WindowKind.export);
    expect(env.c.read(exportProvider).phase, ExportPhase.running);
    expect(env.fake.exportStarts.length, 1);
  });

  testWidgets('the picked file is left alone until the engine replaces it; cancel keeps it', (tester) async {
    final dir = Directory.systemTemp.createTempSync('musian_export');
    addTearDown(() => dir.deleteSync(recursive: true));
    final env = _Env()..pickPath = '${dir.path}/song.wav';
    final old = File(env.pickPath!);
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    for (final bytes in const [<int>[], [1, 2, 3]]) {
      old.writeAsBytesSync(bytes);
      await _start(tester, env);
      expect(old.readAsBytesSync(), bytes);
      env.fake.cancelEndsDone = false;
      await tester.tap(find.byKey(const Key('export-cancel')));
      await tester.pump();
      expect(old.readAsBytesSync(), bytes);
    }
  });

  testWidgets('.wav added after the dialog never replaces an unconfirmed file', (tester) async {
    final dir = Directory.systemTemp.createTempSync('musian_export');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/v1.0.wav').writeAsBytesSync(const [1, 2, 3]);
    final env = _Env()..pickPath = '${dir.path}/v1.0';
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    expect(env.fake.exportStarts, isEmpty);
    expect(env.c.read(hintProvider), contains('v1.0.wav'));
  });

  testWidgets('.wav is appended when missing', (tester) async {
    final env = _Env()..pickPath = 'C:/out/my.song';
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    expect(env.fake.exportStarts.single.path, 'C:/out/my.song.wav');
  });

  testWidgets('Exportar is ignored while the picker is open', (tester) async {
    final env = _Env()..picker = Completer<String?>();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    expect(env.c.read(exportProvider).picking, isTrue);
    await tester.tap(find.byKey(const Key('export-go')));
    await env.c.read(exportProvider.notifier).start();
    await tester.pump();
    expect(env.suggested.length, 1);
    env.picker!.complete('C:/out/song.wav');
    await tester.pump();
    await tester.pump();
    expect(env.fake.exportStarts.length, 1);
    expect(env.c.read(exportProvider).phase, ExportPhase.running);
  });

  testWidgets('done with no files is an error', (tester) async {
    final env = _Env();
    addTearDown(env.c.dispose);
    await _pump(tester, env.c);
    await _start(tester, env);
    env.fake.exportStateValue = 2;
    await tester.pump(const Duration(milliseconds: 100));
    expect(env.c.read(exportProvider).phase, ExportPhase.error);
    expect(env.c.read(hintProvider), 'Não foi possível exportar');
  });
}
