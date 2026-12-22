import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../project/document.dart';
import 'autosave.dart';
import 'hint.dart';
import 'history.dart';
import 'project_file.dart';
import 'save_dialog.dart';

class TemplateInfo {
  const TemplateInfo({required this.name, required this.path});
  final String name;
  final String path;
}

enum TemplateSave { saved, exists, failed }

/// Project templates: `.musian` files in the app's data folder, by name.
class Templates extends Notifier<List<TemplateInfo>> {
  @override
  List<TemplateInfo> build() => const [];

  Future<Directory> _root() async =>
      Directory(p.join((await ref.read(appDataRootProvider)()).path, 'templates'));

  Future<void> refresh() async {
    var found = <TemplateInfo>[];
    try {
      final root = await _root();
      if (await root.exists()) {
        found = [
          await for (final f in root.list(followLinks: false))
            if (f is File && p.extension(f.path).toLowerCase() == '.$kProjectExt')
              TemplateInfo(name: p.basenameWithoutExtension(f.path), path: f.path),
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      }
    } catch (_) {
      // No readable folder: no templates.
    }
    if (ref.mounted) state = found;
  }

  /// Saves the current project as template [name]. The project itself stays
  /// as it was: same file, still unsaved. An existing template is only
  /// replaced with [replace].
  Future<TemplateSave> save(String name, {bool replace = false}) async {
    final clean = safeFileName(name).trim().replaceFirst(RegExp(r'[. ]+$'), '');
    final hint = ref.read(hintProvider.notifier);
    if (clean.isEmpty) {
      hint.show('Dê um nome ao modelo');
      return TemplateSave.failed;
    }
    final history = ref.read(historyProvider.notifier);
    if (history.busy && !await history.settled()) return TemplateSave.failed;
    final file = ref.read(projectFileProvider);
    if (file.busy) {
      hint.show(kProjectBusy);
      return TemplateSave.failed;
    }
    try {
      final doc = captureDocument(ref);
      final root = await _root();
      final path = p.join(root.path, '$clean.$kProjectExt');
      if (!replace && File(path).existsSync()) return TemplateSave.exists;
      await root.create(recursive: true);
      await ref.read(saveGateProvider).track(() async {
        final r = await ref.read(projectFileProvider.notifier).writeDocument(path, doc);
        hint.show(r.missing.isEmpty
            ? 'Modelo salvo: $clean'
            : 'Modelo salvo. Amostras não encontradas: ${r.missing.join(', ')}');
        return true;
      }());
    } catch (_) {
      hint.show('Não foi possível salvar o modelo');
      return TemplateSave.failed;
    }
    await refresh();
    return TemplateSave.saved;
  }

  /// Starts an untitled project from [t] (callers ask about unsaved changes
  /// first).
  Future<bool> open(TemplateInfo t) => ref.read(projectFileProvider.notifier).openCopy(t.path);
}

final templatesProvider = NotifierProvider<Templates, List<TemplateInfo>>(Templates.new);
