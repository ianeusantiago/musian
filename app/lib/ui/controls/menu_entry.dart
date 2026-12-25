import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/shortcuts.dart';

/// A line of the menu bar. With [blocked] it is off and the hint says why.
class MenuEntry extends ConsumerWidget {
  const MenuEntry(this.label, this.onTap,
      {super.key, this.shortcut, this.blocked, this.leading, this.keepFocus = false, this.closes = true, this.itemKey});
  final String label;
  final VoidCallback? onTap;

  /// Id in the shortcut table.
  final String? shortcut;
  final String? blocked;
  final Widget? leading;

  /// The mouse over it does not take the keyboard from a text field.
  final bool keepFocus;
  final bool closes;
  final Key? itemKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = MenuItemButton(
      key: itemKey,
      onPressed: blocked == null ? onTap : null,
      requestFocusOnHover: !keepFocus,
      closeOnActivate: closes,
      leadingIcon: leading,
      shortcut: shortcut == null ? null : shortcutOf(shortcut!),
      child: Text(label),
    );
    if (blocked == null) return item;
    final hint = ref.read(hintProvider.notifier);
    return MouseRegion(onEnter: (_) => hint.tip(blocked!), onExit: (_) => hint.clear(), child: item);
  }
}
