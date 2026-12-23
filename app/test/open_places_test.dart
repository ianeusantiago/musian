import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:musian/main.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/browser.dart';
import 'package:musian/state/project_file.dart';
import 'package:musian/state/project_state.dart';
import 'package:musian/state/sample_preview.dart' show kBrowserSettings;
import 'package:musian/theme/settings.dart';

import 'fake_engine.dart';

/// Records what would be opened.
class _Opened extends ProjectFile {
  final calls = <Object>[];
  @override
  Future<bool> open(String path) async {
    calls.add(('project', path));
    return true;
  }

  @override
  Future<bool> openCopy(String path, {String? label, bool dirty = false}) async {
    calls.add(('copy', path, label, dirty));
    return true;
  }
}

const _template = 'C:/data/templates/Lo-fi.musian';
const _copy = 'C:/data/autosave/s/20260201T120000000-2 Novo som.musian';
const _project = 'C:/docs/Musian/Projetos/x.musian';

void main() {
  late _Opened opened;
  String? picked;
  late ProviderContainer c;

  Future<void> start(WidgetTester tester, {Future<Directory> Function()? docs}) async {
    opened = _Opened();
    c = ProviderContainer(overrides: [
      engineProvider.overrideWithValue(FakeEngine()),
      projectFileProvider.overrideWith(() => opened),
      projectOpenPickerProvider.overrideWithValue(() async => picked),
      appDataRootProvider.overrideWithValue(() async => Directory('C:/data')),
      documentsRootProvider.overrideWithValue(docs ?? () async => Directory('C:/docs')),
      folderReaderProvider.overrideWithValue((_) async => (entries: const <FolderEntry>[], failed: false)),
    ]);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const MusianApp()));
    await tester.pump();
  }

  const asOpened = {
    _template: ('copy', _template, null, false),
    _copy: ('copy', _copy, 'Novo som', true),
    _project: ('project', _project),
  };

  testWidgets('Ctrl+O and the recent list open templates and copies as copies', (tester) async {
    await start(tester);
    for (final MapEntry(key: path, value: call) in asOpened.entries) {
      opened.calls.clear();
      picked = path;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(opened.calls, [call]);

      opened.calls.clear();
      c.read(settingsProvider.notifier).addRecentProject(path);
      await tester.pump();
      await tester.tap(find.text('Arquivo'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('recent-0')));
      await tester.pumpAndSettle();
      expect(opened.calls, [call]);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('a starred template or copy opens as a copy before the folders are known', (tester) async {
    await start(tester, docs: () => Completer<Never>().future);
    for (final path in [_template, _copy]) {
      c.read(appSettingsProvider.notifier).addItem(kBrowserSettings, 'favorites', path);
    }
    c.read(browserProvider.notifier).setTab(BrowserTab.favorites);
    await tester.pump();
    expect(c.read(musianFoldersProvider), isNull);
    for (final path in [_template, _copy]) {
      opened.calls.clear();
      final n = c.read(browserRowsProvider).singleWhere((r) => r.path == path);
      final row = find.descendant(of: find.byKey(const Key('browserTree')), matching: find.text(n.name));
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(opened.calls, [asOpened[path]]);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
