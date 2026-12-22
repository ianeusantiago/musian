import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import 'musian_dialog.dart';

/// Desktop modal around [builder] (see [MusianDialog]); Escape cancels.
/// [hasField]: a text field inside takes the focus.
Future<T?> showMusianDialog<T>(BuildContext context, WidgetBuilder builder, {bool hasField = false}) => showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Cancelar',
      barrierColor: const Color(0x33000000),
      transitionDuration: Duration.zero,
      pageBuilder: (ctx, _, _) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(ctx).pop()},
        child: Focus(
          autofocus: !hasField,
          child: Material(type: MaterialType.transparency, child: Builder(builder: builder)),
        ),
      ),
    );

/// Asks for one line of text; null when cancelled.
Future<String?> showTextPrompt(BuildContext context,
        {required String title, required String message, String initial = '', String action = 'Salvar'}) =>
    showMusianDialog<String>(
        context, (_) => _TextPrompt(title: title, message: message, initial: initial, action: action),
        hasField: true);

/// True when the user picks [action].
Future<bool> showConfirmPrompt(BuildContext context,
        {required String title, required String message, required String action}) async =>
    await showMusianDialog<bool>(
        context,
        (ctx) => MusianDialog(title: title, message: message, actions: [
              (action, () => Navigator.of(ctx).pop(true)),
              ('Cancelar', () => Navigator.of(ctx).pop(false)),
            ])) ??
    false;

/// The flat text field of the prompts, with its text selected.
class PromptField extends StatefulWidget {
  const PromptField({super.key, required this.controller, required this.onSubmitted, this.fieldKey});
  final TextEditingController controller;
  final VoidCallback onSubmitted;
  final Key? fieldKey;

  @override
  State<PromptField> createState() => _PromptFieldState();
}

class _PromptFieldState extends State<PromptField> {
  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final border = OutlineInputBorder(borderSide: BorderSide(color: p.gridLine));
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextField(
        key: widget.fieldKey ?? const Key('promptField'),
        controller: widget.controller,
        autofocus: true,
        maxLength: 80,
        style: TextStyle(fontSize: 12, color: p.text),
        cursorColor: p.accent,
        decoration: InputDecoration(
          isDense: true,
          counterText: '',
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          border: border,
          enabledBorder: border,
          focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: p.accent)),
        ),
        onSubmitted: (_) => widget.onSubmitted(),
      ),
    );
  }
}

class _TextPrompt extends StatefulWidget {
  const _TextPrompt({required this.title, required this.message, required this.initial, required this.action});
  final String title, message, initial, action;

  @override
  State<_TextPrompt> createState() => _TextPromptState();
}

class _TextPromptState extends State<_TextPrompt> {
  late final _ctl = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _ok() {
    final text = _ctl.text.trim();
    if (text.isNotEmpty) Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) => MusianDialog(
        title: widget.title,
        message: widget.message,
        actions: [(widget.action, _ok), ('Cancelar', () => Navigator.of(context).pop())],
        child: PromptField(controller: _ctl, onSubmitted: _ok),
      );
}
