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

/// Closing or replacing the project during a recording; true for "Parar e manter".
Future<bool> showStopRecordingPrompt(BuildContext context) async =>
    await _prompt(context, 'Gravação em andamento',
        'Para continuar, a gravação precisa parar. O que foi gravado fica no projeto.',
        [('Parar e manter', true), ('Cancelar', false)]) ??
    false;

/// Something has kept the window from closing for a while; true for "Fechar
/// mesmo assim". [unsaved] names what would be lost; [copy]: some of it may be
/// in an automatic copy; [writing]: a file is being written. [shown] gets the dialog's context, to take it away when the
/// work ends.
Future<bool> showCloseAnywayPrompt(BuildContext context, String what,
        {required List<String> unsaved, required bool copy, bool writing = true, void Function(BuildContext)? shown}) async =>
    await _prompt(context, 'Fechar mesmo assim?',
        '$what ${writing ? 'Se fechar agora, o arquivo que está sendo gravado pode ficar incompleto. ' : ''}'
        'A versão anterior do projeto continua intacta.'
        '${unsaved.isEmpty ? '' : ' Ainda não foi salvo e se perde: ${unsaved.join('; ')}.'}'
        '${copy ? ' Se houver uma cópia automática do projeto, ela é oferecida na próxima abertura.' : ''}',
        [('Esperar', false), ('Fechar mesmo assim', true)],
        shown: shown) ??
    false;

Future<UnsavedChoice> _choicePrompt(
        BuildContext context, String title, String message, (String, String, String) labels) async =>
    await _prompt(context, title, message, [
      (labels.$1, UnsavedChoice.save),
      (labels.$2, UnsavedChoice.discard),
      (labels.$3, UnsavedChoice.cancel),
    ]) ??
    UnsavedChoice.cancel;

/// Enter picks the first action; Escape or a click outside gives null.
Future<T?> _prompt<T>(BuildContext context, String title, String message, List<(String, T)> actions,
    {void Function(BuildContext)? shown}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Cancelar',
    barrierColor: const Color(0x33000000),
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) {
      shown?.call(ctx);
      void pick(T? c) => Navigator.of(ctx).pop(c);
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => pick(null),
          const SingleActivator(LogicalKeyboardKey.enter): () => pick(actions.first.$2),
        },
        child: Focus(
          autofocus: true,
          child: MusianDialog(
            title: title,
            message: message,
            actions: [for (final a in actions) (a.$1, () => pick(a.$2))],
          ),
        ),
      );
    },
  );
}
