import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import 'about_panel.dart';
import 'shortcuts_panel.dart';

enum ShellPanelKind { shortcuts, about }

/// The panel of Ajuda over the whole window, or null.
class ShellPanel extends Notifier<ShellPanelKind?> {
  @override
  ShellPanelKind? build() => null;
  void open(ShellPanelKind k) => state = k;
  void close() => state = null;
}

final shellPanelProvider = NotifierProvider<ShellPanel, ShellPanelKind?>(ShellPanel.new);

class ShellPanelLayer extends ConsumerWidget {
  const ShellPanelLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (ref.watch(shellPanelProvider)) {
        null => const SizedBox.shrink(),
        ShellPanelKind.shortcuts => const Positioned.fill(child: _Frame(width: 620, child: ShortcutsPanel())),
        ShellPanelKind.about => const Positioned.fill(child: _Frame(width: 340, child: AboutPanel())),
      };
}

/// The panel in the middle; Esc or a click outside closes it.
class _Frame extends ConsumerStatefulWidget {
  const _Frame({required this.width, required this.child});
  final double width;
  final Widget child;

  @override
  ConsumerState<_Frame> createState() => _FrameState();
}

class _FrameState extends ConsumerState<_Frame> {
  final _focus = FocusNode(debugLabel: 'shellPanel');

  @override
  void initState() {
    super.initState();
    // Autofocus would leave the keyboard where it is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_focus.hasFocus) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _close() => ref.read(shellPanelProvider.notifier).close();

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: Focus(
        focusNode: _focus,
        child: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: const ColoredBox(color: Color(0x33000000)),
            ),
          ),
          Center(
            child: Container(
              constraints: BoxConstraints(maxWidth: widget.width, maxHeight: 560),
              margin: const EdgeInsets.all(16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: p.content,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.gridLine),
                boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))],
              ),
              child: widget.child,
            ),
          ),
        ]),
      ),
    );
  }
}
