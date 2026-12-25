import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/browser.dart';
import '../../theme/settings.dart';
import 'controls.dart';

class FilesTab extends ConsumerStatefulWidget {
  const FilesTab({super.key});

  @override
  ConsumerState<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends ConsumerState<FilesTab> {
  /// Folders that do not answer now, looked for when the tab opens and when
  /// one is chosen.
  final _gone = <String>{};
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final s = ref.read(settingsProvider);
    for (final path in [for (final f in UserFolder.values) ?s.folder(f), ...ref.read(browserPacksProvider)]) {
      final there = await Directory(path).exists().catchError((_) => false);
      if (!mounted) return;
      if (there == _gone.contains(path)) setState(() => there ? _gone.remove(path) : _gone.add(path));
    }
  }

  Future<void> _pick(UserFolder f) async {
    if (_picking) return;
    _picking = true;
    try {
      final dir = await ref.read(folderPickerProvider)();
      if (dir == null || !mounted) return;
      ref.read(settingsProvider.notifier).setFolder(f, dir);
      unawaited(_check()); // a drive may not answer
    } finally {
      _picking = false;
    }
  }

  Widget _folder(UserFolder f, String label, String? fallback, {String? note}) {
    final path = ref.watch(settingsProvider.select((s) => s.folder(f)));
    return SettingRow(
      label,
      Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SettingButton('Escolher…', key: Key('set-folder-${f.name}'), onTap: () => _pick(f)),
        SettingButton('Restaurar padrão',
            key: Key('set-folder-${f.name}-default'),
            onTap: path == null ? null : () => ref.read(settingsProvider.notifier).setFolder(f, null)),
      ]),
      note: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SettingNote(path ?? fallback ?? 'Pasta padrão'),
        if (path != null && _gone.contains(path)) const SettingNote('Esta pasta não foi encontrada', alert: true),
        if (path == null && note != null) SettingNote(note),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(musianFoldersProvider);
    final d = ref.read(musianFoldersProvider.notifier).defaults;
    final packs = ref.watch(browserPacksProvider);
    final s = ref.watch(settingsProvider);
    final set = ref.read(settingsProvider.notifier);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingGroup('Pastas', [
        _folder(UserFolder.takes, 'Gravações', d?.recordings,
            note: 'Num projeto salvo, as gravações ficam na pasta Gravações ao lado dele'),
        _folder(UserFolder.projects, 'Projetos', d?.projects),
        _folder(UserFolder.presets, 'Presets', d?.presets),
        const SettingNote('Trocar uma pasta não move nem apaga nada: os arquivos ficam onde estão.'),
      ]),
      SettingGroup('Pastas extras do Browser', [
        for (final (i, x) in packs.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              Expanded(child: SettingNote(_gone.contains(x) ? '$x (não encontrada)' : x, alert: _gone.contains(x))),
              SettingButton('Tirar',
                  key: Key('set-pack-remove-$i'),
                  hint: 'Tira da lista do Browser; a pasta não é apagada',
                  onTap: () => ref.read(browserProvider.notifier).removePack(x)),
            ]),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: SettingButton('Adicionar pasta…',
              key: const Key('set-pack-add'), onTap: () => ref.read(browserProvider.notifier).addPack()),
        ),
      ]),
      SettingGroup('Cópias automáticas', [
        SettingSwitch(
            key: const Key('set-autosave'),
            value: s.autosave,
            label: 'Copiar o projeto de tempos em tempos enquanto houver alterações',
            onChanged: set.setAutosave),
        const SizedBox(height: 6),
        SettingRow(
          'A cada',
          SettingSlider(
            key: const Key('set-autosave-minutes'),
            value: s.autosaveMinutes.toDouble(),
            min: kMinAutosaveMinutes.toDouble(),
            max: kMaxAutosaveMinutes.toDouble(),
            step: 1,
            text: '${s.autosaveMinutes} min',
            onChanged: (v) => set.setAutosaveMinutes(v.round()),
          ),
        ),
        SettingRow(
          'Guardar as últimas',
          SettingSlider(
            key: const Key('set-autosave-keep'),
            value: s.autosaveKeep.toDouble(),
            min: kMinAutosaveKeep.toDouble(),
            max: kMaxAutosaveKeep.toDouble(),
            step: 1,
            text: '${s.autosaveKeep} cópias',
            onChanged: (v) => set.setAutosaveKeep(v.round()),
          ),
          note: const SettingNote('Até 1 GB no total. O trabalho a recuperar nunca é apagado.'),
        ),
        if (!s.autosave)
          const SettingNote('Ao trocar de projeto sem salvar, uma cópia ainda é feita.'),
      ]),
    ]);
  }
}
