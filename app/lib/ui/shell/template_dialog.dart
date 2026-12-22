import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/templates.dart';
import '../../theme/musian_theme.dart';
import '../controls/musian_dialog.dart';

/// Asks for a name and saves the project as a template.
Future<void> showSaveTemplateDialog(BuildContext context) => showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Cancelar',
      barrierColor: const Color(0x33000000),
      transitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => const _SaveTemplate(),
    );

class _SaveTemplate extends ConsumerStatefulWidget {
  const _SaveTemplate();

  @override
  ConsumerState<_SaveTemplate> createState() => _SaveTemplateState();
}

class _SaveTemplateState extends ConsumerState<_SaveTemplate> {
  final _name = TextEditingController();
  bool _busy = false;

  /// The name that turned out to exist: the button now replaces it.
  String? _exists;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text;
    if (_busy || name.trim().isEmpty) return;
    setState(() => _busy = true);
    final r = await ref.read(templatesProvider.notifier).save(name, replace: _exists == name);
    if (!mounted) return;
    if (r == TemplateSave.saved) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _exists = r == TemplateSave.exists ? name : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final border = OutlineInputBorder(borderSide: BorderSide(color: p.gridLine));
    void cancel() => Navigator.of(context).pop();
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): cancel},
      child: Material(
        type: MaterialType.transparency,
        child: MusianDialog(
          title: 'Salvar como modelo',
          message: _exists == null
              ? 'O modelo aparece em Arquivo > Novo a partir de modelo.'
              : 'Já existe um modelo com este nome. Substituir?',
          actions: [(_exists == null ? 'Salvar' : 'Substituir', _save), ('Cancelar', cancel)],
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              key: const Key('templateName'),
              controller: _name,
              autofocus: true,
              maxLength: 80,
              style: TextStyle(fontSize: 12, color: p.text),
              cursorColor: p.accent,
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: 'Nome do modelo',
                hintStyle: TextStyle(fontSize: 12, color: p.textMuted),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                border: border,
                enabledBorder: border,
                focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: p.accent)),
              ),
              onChanged: (_) {
                if (_exists != null) setState(() => _exists = null);
              },
              onSubmitted: (_) => _save(),
            ),
          ),
        ),
      ),
    );
  }
}
