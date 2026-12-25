import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/preset_store.dart';
import '../controls/desktop_menu.dart';
import '../controls/prompts.dart';

/// "Presets" submenu: save, load and delete the presets of one type.
/// [owner] is a context that outlives the menu (for the dialogs).
class PresetSubmenu extends ConsumerWidget {
  const PresetSubmenu({
    super.key,
    required this.owner,
    required this.kind,
    required this.type,
    required this.data,
    required this.onLoad,
    this.suggested = '',
    this.label = 'Presets',
  });
  final BuildContext owner;
  final PresetKind kind;
  final String type;

  /// What "Salvar" writes.
  final Map<String, Object?> Function() data;

  /// False when the preset could not be used.
  final FutureOr<bool> Function(Preset) onLoad;
  final String suggested, label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.read(presetStoreProvider);
    final hint = ref.read(hintProvider.notifier);
    return SubmenuButton(
      key: const Key('presetMenu'),
      menuChildren: [
        MenuItemButton(
          key: const Key('presetSave'),
          onPressed: () => savePreset(owner, store, hint, kind, type, data(), suggested),
          child: const Text('Salvar preset…'),
        ),
        _PresetItems(
          kind: kind,
          type: type,
          onLoad: (x) async => hint.show(await onLoad(x) ? 'Preset: ${x.name}' : 'Não foi possível usar este preset'),
          onDelete: (x) async {
            if (!owner.mounted ||
                !await showConfirmPrompt(owner,
                    title: 'Apagar preset?',
                    message: 'O arquivo de "${x.name}" é apagado do disco. Não dá para desfazer.',
                    action: 'Apagar')) {
              return;
            }
            hint.show(await store.delete(x.path) ? 'Preset apagado: ${x.name}' : 'Não foi possível apagar o preset');
          },
        ),
      ],
      child: Text(label),
    );
  }
}

/// The files, read each time the submenu opens.
class _PresetItems extends ConsumerStatefulWidget {
  const _PresetItems({required this.kind, required this.type, required this.onLoad, required this.onDelete});
  final PresetKind kind;
  final String type;
  final ValueChanged<Preset> onLoad, onDelete;

  @override
  ConsumerState<_PresetItems> createState() => _PresetItemsState();
}

class _PresetItemsState extends ConsumerState<_PresetItems> {
  List<Preset>? _found;

  @override
  void initState() {
    super.initState();
    ref.read(presetStoreProvider).list(widget.kind, widget.type).then((l) {
      if (mounted) setState(() => _found = l);
    });
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    if (found == null || found.isEmpty) return MenuCaption(found == null ? 'Lendo…' : 'Nenhum preset salvo');
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const MenuSeparator(),
      for (final x in found)
        MenuItemButton(key: Key('preset-${x.name}'), onPressed: () => widget.onLoad(x), child: Text(x.name)),
      const MenuSeparator(),
      SubmenuButton(
        key: const Key('presetDelete'),
        menuChildren: [
          for (final x in found)
            MenuItemButton(
                key: Key('presetDelete-${x.name}'), onPressed: () => widget.onDelete(x), child: Text(x.name)),
        ],
        child: const Text('Apagar preset'),
      ),
    ]);
  }
}

/// Asks for a name and writes the preset; an existing one only after a yes.
Future<void> savePreset(BuildContext context, PresetStore store, HintNotifier hint, PresetKind kind, String type,
    Map<String, Object?> data, String suggested) async {
  final name = await showTextPrompt(context,
      title: 'Salvar preset', message: 'Fica em Documentos > Musian > Presets.', initial: suggested);
  if (name == null) return;
  final shown = PresetStore.cleanName(name) ?? name; // the file's
  var r = await store.save(kind, type, name, data);
  if (r == PresetSave.exists) {
    if (!context.mounted ||
        !await showConfirmPrompt(context,
            title: 'Substituir preset?', message: 'Já existe um preset "$shown".', action: 'Substituir')) {
      return;
    }
    r = await store.save(kind, type, name, data, replace: true);
  }
  hint.show(switch (r) {
    PresetSave.saved => 'Preset salvo: $shown',
    PresetSave.sampleFailed => 'Não foi possível copiar os samples: o preset não foi salvo',
    _ => 'Não foi possível salvar o preset',
  });
}
