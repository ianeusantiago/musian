import 'dart:async';

import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_palette.dart';
import '../../theme/settings.dart';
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
    this.actions,
    this.onHidden,
  });

  final WindowKind kind;
  final String title;
  final Widget? actions;
  final Widget child;

  /// Called when the close/minimize animation has finished.
  final VoidCallback? onHidden;

  @override
  Widget build(BuildContext context) => Consumer(builder: (context, ref, _) {
        final list = ref.watch(windowManagerProvider);
        final i = list.indexWhere((w) => w.kind == kind);
        final w = i < 0 ? null : list[i];
        return _Frame(
          window: w,
          title: title,
          actions: actions,
          kind: kind,
          onHidden: onHidden,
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
    this.actions,
    this.onHidden,
  });
  final VoidCallback? onHidden;
  final Widget? actions;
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
    _c.addStatusListener((st) {
      if (st == AnimationStatus.completed && !_visible) {
        widget.onHidden?.call();
      }
    });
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
    if (!ref.read(settingsProvider).animations) {
      _c.value = to;
      // After the frame: closing it changes the workspace that is being built.
      if (to == 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_visible) widget.onHidden?.call();
        });
      }
      return;
    }
    _c.animateWith(SpringSimulation(_spring, _c.value, to, 0));
  }

  /// Takes the keyboard when a click lands on nothing that wants it: keys must
  /// not go on acting on the window or the Playlist used before.
  final _focus = FocusNode(debugLabel: 'window', skipTraversal: true);

  void _clicked() {
    ref.read(windowManagerProvider.notifier).focus(widget.kind);
    final focus = FocusManager.instance;
    FocusNode? before;
    // Once the whole click was handed out: a text field elsewhere that gives
    // the keyboard back because of it does not count as wanting it.
    scheduleMicrotask(() {
      focus.applyFocusChangesIfNeeded();
      before = focus.primaryFocus;
    });
    WidgetsBinding.instance
      // Later than what the click opens (a dialog, a menu), which keeps it.
      ..addPostFrameCallback((_) => scheduleMicrotask(() {
            if (mounted && _visible && !_focus.hasFocus && focus.primaryFocus == before) _focus.requestFocus();
          }))
      ..scheduleFrame(); // a click may change nothing on screen
  }

  @override
  void dispose() {
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  Size get _workspace =>
      context.dependOnInheritedWidgetOfExactType<_WorkspaceScope>()?.size ??
      MediaQuery.sizeOf(context);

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
          // A window fading out (closing/minimizing) must not take clicks.
          child: IgnorePointer(
            ignoring: !_visible,
            child: Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: 0.96 + 0.04 * t,
              child: Listener(
                onPointerDown: (_) => _clicked(),
                child: Focus(
                focusNode: _focus,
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
                        actions: widget.actions,
                        onDrag: (d) => wm.move(k, d, _workspace),
                        onMinimize: () => wm.minimize(k),
                        onMaximize: () => wm.toggleMaximize(k, _workspace),
                        onClose: () => wm.requestClose(k),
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
    this.actions,
    required this.onDrag,
    required this.onMinimize,
    required this.onMaximize,
    required this.onClose,
  });
  final String title;
  final Widget? actions;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onMinimize, onMaximize, onClose;

  @override
  Widget build(BuildContext context) {
    // Over the glass, not in it: its glow covers what it holds, and this bar is
    // all edge.
    return Stack(children: [
      const Positioned.fill(child: GlassPanel(child: SizedBox.expand())),
      GestureDetector(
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
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    // On the purple glass in both themes, like the menu bar.
                    color: Colors.white,
                    shadows: [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
                  ),
                ),
              ),
              ?actions,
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
    ]);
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

class _WorkspaceScope extends InheritedWidget {
  const _WorkspaceScope({required this.size, required super.child});
  final Size size;
  @override
  bool updateShouldNotify(_WorkspaceScope old) => size != old.size;
}

class WindowSpec {
  const WindowSpec({required this.title, required this.child, this.actions});
  final String title;

  /// Small controls in the title bar, before the window buttons.
  final Widget? actions;
  final Widget child;
}

/// Stack host that measures the workspace, paints windows in z-order and
/// keeps closing windows alive until their exit animation ends.
class WindowWorkspace extends ConsumerStatefulWidget {
  const WindowWorkspace({
    super.key,
    required this.background,
    required this.windows,
  });
  final Widget background;
  final Map<WindowKind, WindowSpec> windows;

  @override
  ConsumerState<WindowWorkspace> createState() => _WindowWorkspaceState();
}

class _WindowWorkspaceState extends ConsumerState<WindowWorkspace> {
  Size? _size;
  final Set<WindowKind> _closing = {};
  Set<WindowKind> _prevOpen = {};

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(windowManagerProvider);
    final open = {for (final w in list) w.kind};
    _closing
      ..addAll(_prevOpen.difference(open))
      ..removeAll(open);
    _prevOpen = open;

    return LayoutBuilder(builder: (context, c) {
      final size = c.biggest;
      ref.read(windowManagerProvider.notifier).workspace = size;
      if (_size != size) {
        _size = size;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) ref.read(windowManagerProvider.notifier).clampAll(size);
        });
      }
      Widget win(WindowKind k) {
        final spec = widget.windows[k]!;
        return InternalWindow(
          key: ValueKey(k),
          kind: k,
          title: spec.title,
          actions: spec.actions,
          onHidden: () {
            if (_closing.remove(k) && mounted) setState(() {});
          },
          child: spec.child,
        );
      }

      return _WorkspaceScope(
        size: size,
        child: Stack(children: [
          Positioned.fill(child: widget.background),
          for (final k in _closing)
            if (widget.windows.containsKey(k)) win(k),
          for (final w in list)
            if (widget.windows.containsKey(w.kind)) win(w.kind),
        ]),
      );
    });
  }
}
