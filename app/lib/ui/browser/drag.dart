import 'package:material_ui/material_ui.dart';

import '../../state/browser_drag.dart';
import '../../theme/musian_theme.dart';

/// [child] can be dragged out as [data]. The drop position is the pointer's.
class BrowserDraggable extends StatelessWidget {
  const BrowserDraggable({super.key, required this.data, required this.child, this.onStarted, this.onEnd});
  final BrowserDrag data;
  final Widget child;
  final VoidCallback? onStarted, onEnd;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Draggable<BrowserDrag>(
      data: data,
      maxSimultaneousDrags: 1,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: onStarted,
      onDragEnd: (_) => onEnd?.call(),
      feedback: Transform.translate(
        offset: const Offset(12, 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: p.panel,
            border: Border.all(color: p.accent),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(data.name,
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w400, color: p.text, decoration: TextDecoration.none)),
        ),
      ),
      child: child,
    );
  }
}
