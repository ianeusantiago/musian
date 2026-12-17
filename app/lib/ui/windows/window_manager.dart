import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum WindowKind { channelRack, pianoRoll, mixer }

const Size kMinWindowSize = Size(240, 140);

class WindowState {
  const WindowState({
    required this.kind,
    required this.rect,
    this.minimized = false,
    this.maximized = false,
    this.restoreRect,
  });

  final WindowKind kind;
  final Rect rect;
  final bool minimized;
  final bool maximized;
  final Rect? restoreRect;

  WindowState copyWith({
    Rect? rect,
    bool? minimized,
    bool? maximized,
    Rect? restoreRect,
  }) =>
      WindowState(
        kind: kind,
        rect: rect ?? this.rect,
        minimized: minimized ?? this.minimized,
        maximized: maximized ?? this.maximized,
        restoreRect: restoreRect ?? this.restoreRect,
      );
}

Rect _defaultRect(WindowKind k) => switch (k) {
      WindowKind.channelRack => const Rect.fromLTWH(40, 40, 560, 220),
      WindowKind.pianoRoll => const Rect.fromLTWH(120, 100, 720, 420),
      WindowKind.mixer => const Rect.fromLTWH(60, 200, 900, 360),
    };

/// Floating window state; list order is z-order (last on top).
class WindowManager extends Notifier<List<WindowState>> {
  @override
  List<WindowState> build() => const [];

  int _idx(WindowKind k) => state.indexWhere((w) => w.kind == k);

  void _update(WindowKind k, WindowState Function(WindowState) f) {
    final i = _idx(k);
    if (i < 0) return;
    final next = [...state];
    next[i] = f(next[i]);
    state = next;
  }

  void open(WindowKind k) {
    final i = _idx(k);
    final w = i < 0
        ? WindowState(kind: k, rect: _defaultRect(k))
        : state[i].copyWith(minimized: false);
    state = [...state.where((e) => e.kind != k), w];
  }

  void toggle(WindowKind k) {
    final i = _idx(k);
    if (i >= 0 && i == state.length - 1 && !state[i].minimized) {
      close(k);
    } else {
      open(k);
    }
  }

  void close(WindowKind k) =>
      state = state.where((w) => w.kind != k).toList();

  void focus(WindowKind k) {
    final i = _idx(k);
    if (i < 0 || i == state.length - 1) return;
    state = [...state.where((e) => e.kind != k), state[i]];
  }

  void move(WindowKind k, Offset delta, Size workspace) {
    _update(k, (w) {
      if (w.maximized) return w;
      return w.copyWith(rect: _clamped(w.rect.shift(delta), workspace));
    });
  }

  void resize(WindowKind k, Size size, Size workspace) {
    _update(k, (w) {
      if (w.maximized) return w;
      return w.copyWith(
        rect: Rect.fromLTWH(
          w.rect.left,
          w.rect.top,
          math.max(size.width, kMinWindowSize.width),
          math.max(size.height, kMinWindowSize.height),
        ),
      );
    });
  }

  void toggleMaximize(WindowKind k, Size workspace) {
    _update(k, (w) {
      if (w.maximized) {
        return WindowState(
            kind: k, rect: w.restoreRect ?? w.rect, minimized: w.minimized);
      }
      return WindowState(
        kind: k,
        rect: Offset.zero & workspace,
        minimized: w.minimized,
        maximized: true,
        restoreRect: w.rect,
      );
    });
    focus(k);
  }

  /// Re-clamps every window after the workspace size changed.
  void clampAll(Size workspace) {
    state = [
      for (final w in state)
        if (w.maximized)
          w.copyWith(rect: Offset.zero & workspace)
        else
          w.copyWith(rect: _clamped(w.rect, workspace)),
    ];
  }

  static Rect _clamped(Rect r, Size ws) {
    final left = r.left.clamp(40 - r.width, ws.width - 40).toDouble();
    final top = r.top.clamp(0, math.max(0, ws.height - 40)).toDouble();
    return Rect.fromLTWH(left, top, r.width, r.height);
  }

  void minimize(WindowKind k) =>
      _update(k, (w) => w.copyWith(minimized: true));
}

final windowManagerProvider =
    NotifierProvider<WindowManager, List<WindowState>>(WindowManager.new);
