import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';

enum UnsavedChoice { save, discard, cancel }

/// Small desktop-styled modal (no Material dialog): title, message and a row
/// of flat buttons. Escape or a click outside picks the last action.
class MusianDialog extends StatelessWidget {
  const MusianDialog({super.key, required this.title, required this.message, required this.actions, this.child});

  final String title;
  final String message;

  /// Optional content between the message and the buttons.
  final Widget? child;

  /// Label -> callback, laid out left to right; the first one is the default.
  final List<(String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Center(
      child: Container(
        width: 360,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        decoration: BoxDecoration(
          color: p.panel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: p.gridLine),
          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))],
        ),
        child: DefaultTextStyle(
          style: TextStyle(fontSize: 12, color: p.text),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text)),
              const SizedBox(height: 8),
              Text(message, style: TextStyle(color: p.textMuted)),
              ?child,
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < actions.length; i++)
                      DialogButton(label: actions[i].$1, primary: i == 0, onTap: actions[i].$2),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Flat button of [MusianDialog].
class DialogButton extends StatefulWidget {
  const DialogButton({super.key, required this.label, required this.primary, required this.onTap});
  final String label;
  final bool primary;
  final VoidCallback onTap;

  @override
  State<DialogButton> createState() => _DialogButtonState();
}

class _DialogButtonState extends State<DialogButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final bg = widget.primary ? p.accent : p.content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: _hover ? Color.lerp(bg, Colors.white, .15) : bg,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: p.gridLine),
          ),
          child: Text(widget.label,
              style: TextStyle(fontSize: 12, color: widget.primary ? Colors.white : p.text)),
        ),
      ),
    );
  }
}

/// "Salvar alterações?" — Salvar / Não salvar / Cancelar.
Future<UnsavedChoice> showUnsavedPrompt(BuildContext context, String name) => _choicePrompt(
    context, 'Salvar alterações?', 'O projeto "$name" tem alterações não salvas.',
    ('Salvar', 'Não salvar', 'Cancelar'));

/// Audio editor with unapplied edits: Aplicar / Descartar / Cancelar
/// (save = Aplicar, discard = Descartar).
Future<UnsavedChoice> showEditorChangesPrompt(BuildContext context, String name) => _choicePrompt(
    context, 'Aplicar alterações?', 'O editor de áudio tem edições não aplicadas em "$name".',
    ('Aplicar', 'Descartar', 'Cancelar'));

Future<UnsavedChoice> _choicePrompt(
    BuildContext context, String title, String message, (String, String, String) labels) async {
  final r = await showGeneralDialog<UnsavedChoice>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Cancelar',
    barrierColor: const Color(0x33000000),
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) {
      void pick(UnsavedChoice c) => Navigator.of(ctx).pop(c);
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => pick(UnsavedChoice.cancel),
          const SingleActivator(LogicalKeyboardKey.enter): () => pick(UnsavedChoice.save),
        },
        child: Focus(
          autofocus: true,
          child: MusianDialog(
            title: title,
            message: message,
            actions: [
              (labels.$1, () => pick(UnsavedChoice.save)),
              (labels.$2, () => pick(UnsavedChoice.discard)),
              (labels.$3, () => pick(UnsavedChoice.cancel)),
            ],
          ),
        ),
      );
    },
  );
  return r ?? UnsavedChoice.cancel;
}
