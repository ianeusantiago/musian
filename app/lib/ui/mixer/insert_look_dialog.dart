import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/mixer.dart';
import '../../theme/musian_theme.dart';
import '../controls/musian_dialog.dart';
import '../controls/prompts.dart';
import 'insert_icons.dart';

/// F2 / middle click: name, colour and icon of insert [i], one undo step.
Future<void> showInsertLookDialog(BuildContext context, WidgetRef ref, int i) async {
  final mixer = ref.read(mixerProvider.notifier);
  final look = await showMusianDialog<InsertLook>(context, (_) => _LookDialog(ref.read(mixerProvider)[i].look), hasField: true);
  if (look != null) mixer.setLook(i, look);
}

class _LookDialog extends StatefulWidget {
  const _LookDialog(this.look);
  final InsertLook look;

  @override
  State<_LookDialog> createState() => _LookDialogState();
}

class _LookDialogState extends State<_LookDialog> {
  late final _name = TextEditingController(text: widget.look.name);
  late int? _color = widget.look.colorIndex;
  late String? _icon = widget.look.icon;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _ok() => Navigator.of(context).pop((name: _name.text.trim(), colorIndex: _color, icon: _icon));

  Widget _cell(MusianPalette p, Key key, bool on, VoidCallback onTap, {Color? fill, IconData? icon}) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(onTap),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: fill ?? p.contentAlt,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: on ? p.accent : p.gridLine, width: on ? 2 : 1),
            ),
            child: icon == null ? null : Icon(icon, size: 14, color: p.text),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return MusianDialog(
      title: 'Nome, cor e ícone',
      message: 'Aparência do insert no Mixer.',
      actions: [('Aplicar', _ok), ('Cancelar', () => Navigator.of(context).pop())],
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        PromptField(fieldKey: const Key('mixNameField'), controller: _name, onSubmitted: _ok),
        const SizedBox(height: 10),
        Wrap(spacing: 5, runSpacing: 5, children: [
          _cell(p, const Key('lookColorNone'), _color == null, () => _color = null, icon: Icons.block),
          for (final (k, c) in p.trackStrip.indexed)
            _cell(p, Key('lookColor$k'), _color == k, () => _color = k, fill: c),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 5, runSpacing: 5, children: [
          _cell(p, const Key('lookIconNone'), _icon == null, () => _icon = null, icon: Icons.block),
          for (final e in kInsertIcons.entries)
            _cell(p, Key('lookIcon-${e.key}'), _icon == e.key, () => _icon = e.key, icon: e.value),
        ]),
      ]),
    );
  }
}
