import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/settings.dart';
import 'autosave.dart';
import 'browser.dart' show ProjectPlace, musianFoldersProvider;
import 'hint.dart';
import 'project_file.dart';
import 'project_state.dart';
import 'templates.dart';

/// Creates the engine with the saved output and rate.
Future<void> startEngine(ProviderContainer c) {
  final s = c.read(settingsProvider);
  return c.read(engineProvider).init(sampleRate: s.sampleRate, output: s.output);
}

/// Opens what the user wants to begin with, unless there is work to recover
/// or something was already done. The templates and the crashed sessions must
/// have been looked for.
Future<void> openStartProject(ProviderContainer c) async {
  final s = c.read(settingsProvider);
  final file = c.read(projectFileProvider.notifier);
  bool untouched() {
    final f = c.read(projectFileProvider);
    return !f.dirty && !f.busy && f.path == null && file.edits == 0 && file.identity == 0;
  }

  if (s.startWith == StartWith.empty || !untouched() || c.read(autosaveProvider).offers.isNotEmpty) return;
  final hint = c.read(hintProvider.notifier);
  if (s.startWith == StartWith.last) {
    final path = s.recentProjects.firstOrNull;
    if (path == null) return;
    if (!await File(path).exists()) {
      hint.show('O último projeto não foi encontrado');
      return;
    }
    // A template or automatic copy never opens as the file it is in.
    if (await c.read(musianFoldersProvider.notifier).placeOf(path) != ProjectPlace.project) return;
    if (untouched()) await file.open(path);
    return;
  }
  final t = c.read(templatesProvider).where((t) => t.name == s.startTemplate).firstOrNull;
  if (t == null) {
    hint.show('O modelo "${s.startTemplate}" não foi encontrado');
    return;
  }
  await c.read(templatesProvider.notifier).open(t);
}
