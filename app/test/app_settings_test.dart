import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musian/state/app_settings.dart';
import 'package:musian/state/autosave.dart';
import 'package:musian/state/hint.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  File file() => File(p.join(root.path, kSettingsFile));
  Map<String, Object?> saved() => jsonDecode(file().readAsStringSync()) as Map<String, Object?>;

  setUp(() => root = Directory.systemTemp.createTempSync('musian_settings'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<ProviderContainer> start() async {
    final c = ProviderContainer(overrides: [appDataRootProvider.overrideWithValue(() async => root)]);
    addTearDown(c.dispose);
    await c.read(appSettingsProvider.notifier).load();
    return c;
  }

  AppSettingsStore store(ProviderContainer c) => c.read(appSettingsProvider.notifier);

  test('values survive a restart; the wrong type falls back', () async {
    final a = await start();
    expect(a.read(appSettingsProvider).get('browser', 'width', 210.0), 210.0);
    store(a)
      ..set('browser', 'width', 300)
      ..set('browser', 'packs', ['C:/a', 'D:/ação']);
    await store(a).flush();
    final s = (await start()).read(appSettingsProvider);
    expect(s.get('browser', 'width', 210.0), 300.0); // written as an int
    expect(s.strings('browser', 'packs'), ['C:/a', 'D:/ação']);
    expect(s.get('browser', 'packs', 'x'), 'x');
    expect(s.strings('browser', 'width'), isEmpty);
    expect(saved()['version'], kSettingsVersion);
  });

  test('saves by itself after a change', () async {
    final a = await start();
    store(a).set('browser', 'visible', false);
    for (var i = 0; i < 100 && !file().existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect((saved()['browser'] as Map)['visible'], false);
  });

  test('unknown keys and what another window saved are kept', () async {
    file().writeAsStringSync('{"version":1,"midi":{"port":"X"},"browser":{"future":[1],"width":250}}');
    final a = await start();
    final b = await start();
    store(b).set('browser', 'visible', false);
    await store(b).flush();
    store(a).set('browser', 'width', 260);
    await store(a).flush();
    expect(saved(), {
      'version': 1,
      'midi': {'port': 'X'},
      'browser': {'future': [1], 'width': 260, 'visible': false},
    });
  });

  test('a damaged file: defaults, and the old one is set aside before saving', () async {
    file().writeAsStringSync('{"browser": {"wid');
    final a = await start();
    expect(a.read(appSettingsProvider).get('browser', 'width', 210.0), 210.0);
    expect(file().readAsStringSync(), '{"browser": {"wid');
    store(a).set('browser', 'width', 300);
    await store(a).flush();
    expect((saved()['browser'] as Map)['width'], 300);
    expect(File(p.join(root.path, kDamagedSettingsFile)).readAsStringSync(), '{"browser": {"wid');
  });

  test('a file from a newer version: defaults, never written', () async {
    const newer = '{"version":99,"browser":{"width":{"left":1}}}';
    file().writeAsStringSync(newer);
    final a = await start();
    store(a).set('browser', 'width', 300);
    await store(a).flush();
    expect(a.read(appSettingsProvider).get('browser', 'width', 210.0), 300.0); // for this session
    expect(file().readAsStringSync(), newer);
  });

  test('a folder in the way or a read-only file: works for this session and says so', () async {
    file().writeAsStringSync('{"version":1}');
    await Process.run('attrib', ['+R', file().path]);
    addTearDown(() => Process.run('attrib', ['-R', file().path]));
    final a = await start();
    store(a).set('browser', 'width', 300);
    await store(a).flush();
    expect(a.read(appSettingsProvider).get('browser', 'width', 210.0), 300.0);
    expect(a.read(hintProvider), kSettingsNotSavedHint);
    await Process.run('attrib', ['-R', file().path]);
    store(a).set('browser', 'visible', true); // possible again: nothing was lost
    await store(a).flush();
    expect(saved()['browser'], {'width': 300, 'visible': true});
  }, testOn: 'windows');

  test('without load nothing touches the disk', () async {
    final c = ProviderContainer(overrides: [appDataRootProvider.overrideWithValue(() async => root)]);
    addTearDown(c.dispose);
    store(c).set('browser', 'width', 300);
    await store(c).flush();
    expect(c.read(appSettingsProvider).get('browser', 'width', 210.0), 300.0);
    expect(root.listSync(), isEmpty);
  });
}
