import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';

/// Search box of the Browser and the Plugin Picker.
class MusianSearchField extends StatelessWidget {
  const MusianSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    required this.onEscape,
    this.onDown,
    this.onSubmitted,
    this.fieldKey,
    this.focusNode,
    this.keepFocus = false,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback onEscape;
  final VoidCallback? onDown, onSubmitted;
  final Key? fieldKey;
  final FocusNode? focusNode;

  /// A click elsewhere leaves the keyboard here; else it goes back to where it
  /// was (the field's own way would leave the shell's shortcuts without it).
  final bool keepFocus;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    OutlineInputBorder border(Color c) =>
        OutlineInputBorder(borderSide: BorderSide(color: c), borderRadius: BorderRadius.circular(4));
    // The text keys (Delete, Home…) stay here instead of reaching the shell's
    // shortcuts.
    return DefaultTextEditingShortcuts(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): onEscape,
          const SingleActivator(LogicalKeyboardKey.arrowDown): ?onDown,
        },
        child: TextField(
          key: fieldKey,
          controller: controller,
          focusNode: focusNode,
          maxLength: 200,
          style: TextStyle(fontSize: 12, color: p.text),
          cursorColor: p.accent,
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            filled: true,
            fillColor: p.content.withValues(alpha: .85),
            hintText: hint,
            hintStyle: TextStyle(fontSize: 12, color: p.textMuted),
            contentPadding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
            border: border(p.gridLine),
            enabledBorder: border(p.gridLine),
            focusedBorder: border(p.accent),
          ),
          onTapOutside: (_) {
            if (!keepFocus) {
              FocusManager.instance.primaryFocus?.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
            }
          },
          onChanged: onChanged,
          onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
        ),
      ),
    );
  }
}
