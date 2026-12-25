import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/file_search.dart';
import '../../state/shortcuts.dart';
import '../../theme/musian_theme.dart';
import '../browser/search_field.dart';
import 'shell_panel.dart';

/// Every shortcut of the table, by window, with a search over names and keys.
class ShortcutsPanel extends ConsumerStatefulWidget {
  const ShortcutsPanel({super.key});

  @override
  ConsumerState<ShortcutsPanel> createState() => _ShortcutsPanelState();
}

class _ShortcutsPanelState extends ConsumerState<ShortcutsPanel> {
  final _query = TextEditingController();
  final _focus = FocusNode(debugLabel: 'shortcutsSearch');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final words = searchWords(_query.text);
    final found = [
      for (final s in kShortcuts)
        if (matchesWords(foldName('${s.label} ${s.section.label} ${shortcutText(s.keys)}'), words)) s,
    ];
    return Column(
      key: const Key('shortcutsPanel'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Atalhos do teclado', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text)),
        const SizedBox(height: 10),
        MusianSearchField(
          fieldKey: const Key('shortcutsSearch'),
          controller: _query,
          focusNode: _focus,
          keepFocus: true,
          hint: 'Procurar por nome ou tecla',
          onChanged: (_) => setState(() {}),
          onEscape: () => ref.read(shellPanelProvider.notifier).close(),
        ),
        Flexible(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (found.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text('Nada encontrado', style: TextStyle(fontSize: 12, color: p.textMuted)),
                ),
              for (final section in ShortcutSection.values)
                if (found.where((s) => s.section == section).toList() case final rows when rows.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 4),
                    child: Text(section.label.toUpperCase(),
                        style: TextStyle(fontSize: 9, letterSpacing: 1, color: p.textMuted)),
                  ),
                  Wrap(spacing: 24, children: [
                    for (final s in rows)
                      SizedBox(
                        width: 270,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.gridLine))),
                          child: Row(children: [
                            Expanded(child: Text(s.label, style: TextStyle(fontSize: 12, color: p.text))),
                            const SizedBox(width: 8),
                            Text(shortcutText(s.keys), style: musianMono.copyWith(fontSize: 11, color: p.textMuted)),
                          ]),
                        ),
                      ),
                  ]),
                ],
            ]),
          ),
        ),
      ],
    );
  }
}
