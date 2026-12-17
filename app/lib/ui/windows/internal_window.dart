import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_palette.dart';
import '../chrome/glass_panel.dart';
import 'window_manager.dart';

const _spring = SpringDescription(mass: 1, stiffness: 400, damping: 22);
// ~0.35 s settle, bounce about 0.1.

/// Floating window; must be a direct child of the workspace [Stack].
/// Keep it mounted: it animates in/out as its kind opens/closes.
class InternalWindow extends StatelessWidget {
  const InternalWindow({
    super.key,
    required this.kind,
    required this.title,
    required this.child,
  });

  final WindowKind kind;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Consumer(builder: (context, ref, _) {
        final list = ref.watch(windowManagerProvider);
        final i = list.indexWhere((w) => w.kind == kind);
        final w = i < 0 ? null : list[i];
        return _Frame(
          window: w,
          title: title,
          kind: kind,
          child: child,
        );
      });
}

class _Frame extends ConsumerStatefulWidget {
  const _Frame({
    required this.window,
    required this.title,
    required this.kind,
    required this.child,
  });
  final WindowState? window;
  final String title;
  final WindowKind kind;
  final Widget child;

  @override
  ConsumerState<_Frame> createState() => _FrameState();
}

class _FrameState extends ConsumerState<_Frame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController.unbounded(vsync: this, value: 0);
  WindowState? _last;

  bool get _visible => widget.window != null && !widget.window!.minimized;

  @override
  void initState() {
    super.initState();
    _last = widget.window;
    if (_visible) _run(1);
  }

  @override
  void didUpdateWidget(_Frame old) {
    super.didUpdateWidget(old);
    if (widget.window != null) _last = widget.window;
    final was = old.window != null && !old.window!.minimized;
    if (was != _visible) _run(_visible ? 1 : 0);
  }

  void _run(double to) {
    _c.animateWith(SpringSimulation(_spring, _c.value, to, 0));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Size get _workspace => MediaQuery.sizeOf(context);

  @override
  Widget build(BuildContext context) {
    final w = _last;
    if (w == null) return const SizedBox.shrink();
    final p = Theme.of(context).extension<MusianPalette>()!;
    final wm = ref.read(windowManagerProvider.notifier);
    final k = widget.kind;
    const radius = BorderRadius.all(Radius.circular(12));

    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        if (!_visible && t.abs() < 0.01) return const SizedBox.shrink();
        final r = w.rect;
        return Positioned(
          left: r.left,
          top: r.top,
          width: r.width,
          height: r.height,
          child: Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: 0.96 + 0.04 * t,
              child: Listener(
                onPointerDown: (_) => wm.focus(k),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x8C140032),
                        blurRadius: 50,
                        spreadRadius: -10,
                        offset: Offset(0, 24),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Column(children: [
                      _TitleBar(
                        title: widget.title,
                        textColor: p.text,
                        onDrag: (d) => wm.move(k, d, _workspace),
                        onMinimize: () => wm.minimize(k),
                        onMaximize: () => wm.toggleMaximize(k, _workspace),
                        onClose: () => wm.close(k),
                      ),
                      Expanded(
                        child: Stack(children: [
                          Positioned.fill(
                            child: ColoredBox(
                                color: p.content, child: widget.child),
                          ),
                          Positioned(
                            right: 0,
                            bottom: 0,
                            child: GestureDetector(
                              key: Key('resize-${k.name}'),
                              behavior: HitTestBehavior.opaque,
                              onPanUpdate: (d) => wm.resize(
                                  k,
                                  w.rect.size + d.delta,
                                  _workspace),
                              child: MouseRegion(
                                cursor: SystemMouseCursors.resizeDownRight,
                                child: const SizedBox(width: 16, height: 16),
                              ),
                            ),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TitleBar extends StatelessWidget {
  const _TitleBar({
    required this.title,
    required this.textColor,
    required this.onDrag,
    required this.onMinimize,
    required this.onMaximize,
    required this.onClose,
  });
  final String title;
  final Color textColor;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onMinimize, onMaximize, onClose;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      child: GestureDetector(
        key: const Key('window-title'),
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => onDrag(d.delta),
        child: SizedBox(
          height: 28,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(children: [
              Expanded(
                child: Text(
                  title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: textColor,
                  ),
                ),
              ),
              _Dot(key: const Key('win-min'), onTap: onMinimize,
                  color: const Color(0xFFFFC857)),
              const SizedBox(width: 6),
              _Dot(key: const Key('win-max'), onTap: onMaximize,
                  color: const Color(0xFF5BD68A)),
              const SizedBox(width: 6),
              _Dot(key: const Key('win-close'), onTap: onClose,
                  color: const Color(0xFFFF5F6D)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({super.key, required this.onTap, required this.color});
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              border: Border.all(color: const Color(0x33000000)),
            ),
          ),
        ),
      );
}
