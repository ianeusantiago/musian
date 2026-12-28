import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What lies over the windows and has the keyboard while it is there: Tab stays
/// inside, so no key reaches what is behind, and Esc is [onEscape]. Autofocus
/// would leave the keyboard where it is; a click inside takes it back. Once it is gone, the keyboard goes
/// back to what had it.
class KeyboardOwner extends StatefulWidget {
  const KeyboardOwner({super.key, required this.label, required this.onEscape, required this.child});
  final String label;
  final VoidCallback onEscape;
  final Widget child;

  @override
  State<KeyboardOwner> createState() => _KeyboardOwnerState();
}

class _KeyboardOwnerState extends State<KeyboardOwner> {
  late final _scope = FocusScopeNode(debugLabel: widget.label);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scope.hasFocus) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onEscape},
        child: Listener(
          onPointerDown: (_) {
            if (!_scope.hasFocus) _scope.requestFocus();
          },
          child: FocusScope(node: _scope, child: widget.child),
        ),
      );
}
