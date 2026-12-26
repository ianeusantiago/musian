import 'dart:async';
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

  /// Saves until it is saved: a busy disk or an antivirus may hold a file for
  /// longer than one attempt lasts.
  Future<void> save(ProviderContainer c) async {
    final clock = Stopwatch()..start();
    do {
      await store(c).flush();
    } while (store(c).pending && clock.elapsed < const Duration(seconds: 20));
    expect(store(c).pending, isFalse, reason: 'not saved in 20 s');
  }

  test('a folder that cannot be written does not hold up closing', () async {
    final a = await start();
    final block = Directory('${file().path}.lock')..createSync(); // no lock can be had
    store(a).set('browser', 'width', 300);
    final clock = Stopwatch()..start();
    await store(a).close();
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
    expect(store(a).pending, isTrue);
    // Closing was cancelled: nothing was lost.
    block.deleteSync();
    await save(a);
    expect((saved()['browser'] as Map)['width'], 300);
  });

  test('closing does not wait for a long attempt already under way', () async {
    final a = await start();
    Directory('${file().path}.lock').createSync();
    store(a).set('browser', 'width', 300);
    unawaited(store(a).flush());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final clock = Stopwatch()..start();
    await store(a).close();
    expect(clock.elapsed, lessThan(const Duration(milliseconds: 1500)));
  });

  test('closing writes what is pending', () async {
    final a = await start();
    store(a).set('browser', 'width', 310);
    await store(a).close();
    await save(a);
    expect((saved()['browser'] as Map)['width'], 310);
  });

  test('values survive a restart; the wrong type falls back', () async {
    final a = await start();
    expect(a.read(appSettingsProvider).get('browser', 'width', 210.0), 210.0);
    store(a)
      ..set('browser', 'width', 300)
      ..set('browser', 'packs', ['C:/a', 'D:/ação']);
    await save(a);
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
    await save(a); // until it let go of the lock
    expect((saved()['browser'] as Map)['visible'], false);
  });

  test('unknown keys and what another window saved are kept', () async {
    file().writeAsStringSync('{"version":1,"midi":{"port":"X"},"browser":{"future":[1],"width":250}}');
    final a = await start();
    final b = await start();
    store(b).set('browser', 'visible', false);
    await save(b);
    store(a).set('browser', 'width', 260);
    await save(a);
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
    await save(a);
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
    expect(a.read(hintProvider), kNewerSettingsHint);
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
    await save(a);
    expect(saved()['browser'], {'width': 300, 'visible': true});
  }, testOn: 'windows');

  test('two windows starring, tagging and adding keep both changes', () async {
    final a = await start(), b = await start();
    store(a)
      ..addItem('browser', 'favorites', 'a.wav')
      ..setEntry('browser', 'tags', 'a.wav', ['grave']);
    store(b)
      ..addItem('browser', 'favorites', 'b.wav')
      ..setEntry('browser', 'tags', 'b.wav', ['agudo']);
    await Future.wait([save(a), save(b)]);
    expect((saved()['browser'] as Map)['favorites'], unorderedEquals(['a.wav', 'b.wav']));
    expect((saved()['browser'] as Map)['tags'], {'a.wav': ['grave'], 'b.wav': ['agudo']});
    store(a)
      ..removeItem('browser', 'favorites', 'a.wav')
      ..setEntry('browser', 'tags', 'a.wav', null);
    await save(a);
    expect((saved()['browser'] as Map)['favorites'], ['b.wav']);
    expect((saved()['browser'] as Map)['tags'], {'b.wav': ['agudo']});
    // What was merged shows here too.
    expect(a.read(appSettingsProvider).strings('browser', 'favorites'), ['b.wav']);
    store(a)
      ..addItem('browser', 'favorites', 'b.wav')
      ..addItem('browser', 'favorites', 'b.wav');
    await save(a);
    expect((saved()['browser'] as Map)['favorites'], ['b.wav']);
  });

  test('many windows writing at once lose nothing', () async {
    final all = [for (var i = 0; i < 6; i++) await start()];
    for (final (i, c) in all.indexed) {
      store(c).addItem('browser', 'favorites', '$i.wav');
    }
    await Future.wait([for (final c in all) save(c)]);
    expect((saved()['browser'] as Map)['favorites'], hasLength(6));
  });

  test('a file held while the app starts is read before it is written', () async {
    file().writeAsStringSync('{"version":1,"browser":{"favorites":["old.wav"],"width":280}}');
    final held = file().openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
    final a = await start();
    expect(a.read(appSettingsProvider).strings('browser', 'favorites'), isEmpty);
    store(a).addItem('browser', 'favorites', 'new.wav');
    await store(a).flush(); // still held: nothing is lost, nothing written
    held.closeSync();
    expect((saved()['browser'] as Map)['favorites'], ['old.wav']);
    store(a).set('browser', 'visible', false);
    await save(a);
    expect(saved()['browser'], {'favorites': ['old.wav', 'new.wav'], 'width': 280, 'visible': false});
    final s = a.read(appSettingsProvider);
    expect(s.get('browser', 'width', 210.0), 280.0); // taken over late
    expect(s.strings('browser', 'favorites'), ['old.wav', 'new.wav']);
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
