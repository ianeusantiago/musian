import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/effects.dart' show kFxWindowSize;

/// [effect] is the single plugin window; [WindowState.fx] says which
/// (insert, slot) it shows. [synth] is the Musian Synth plugin window;
/// [WindowState.channel] says which synth channel it shows.
/// [instrument] is the window of an instrument channel, in its own size.
/// [export] is the modal Export window (Ctrl+R), drawn by the shell above
/// the workspace. [settings] is Configurações (F10).
enum WindowKind { channelRack, pianoRoll, mixer, effect, synth, export, automation, audioEditor, channelSettings, instrument, settings, clock, performance }

const Size kMinWindowSize = Size(240, 140);

class WindowState {
  const WindowState({
    required this.kind,
    required this.rect,
    this.minimized = false,
    this.maximized = false,
    this.restoreRect,
    this.fx,
    this.channel,
  });

  final WindowKind kind;

  /// (insert, slot) for [WindowKind.effect].
  final (int, int)? fx;

  /// Channel id for [WindowKind.synth] and [WindowKind.instrument]; app automation id for
  /// [WindowKind.automation].
  final int? channel;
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
        fx: fx,
        channel: channel,
      );
}

Rect _defaultRect(WindowKind k) => switch (k) {
      WindowKind.channelRack => const Rect.fromLTWH(40, 40, 560, 220),
      WindowKind.pianoRoll => const Rect.fromLTWH(120, 100, 720, 420),
      WindowKind.mixer => const Rect.fromLTWH(60, 120, 960, 560),
      WindowKind.effect => const Rect.fromLTWH(380, 160, 420, 220),
      WindowKind.synth => const Rect.fromLTWH(200, 60, 720, 520),
      WindowKind.export => const Rect.fromLTWH(300, 100, 420, 330),
      WindowKind.automation => const Rect.fromLTWH(160, 140, 640, 300),
      WindowKind.audioEditor => const Rect.fromLTWH(140, 80, 820, 380),
      WindowKind.channelSettings => const Rect.fromLTWH(260, 90, 560, 400),
      WindowKind.instrument => const Rect.fromLTWH(180, 70, 640, 400),
      WindowKind.clock => const Rect.fromLTWH(320, 80, 460, 190),
      WindowKind.performance => const Rect.fromLTWH(340, 90, 460, 380),
      WindowKind.settings => const Rect.fromLTWH(220, 50, 640, 520),
    };

/// Floating window state; list order is z-order (last on top).
class WindowManager extends Notifier<List<WindowState>> {
  @override
  List<WindowState> build() => const [];

  /// Size of the area the windows float in (set by the workspace).
  Size workspace = const Size(1280, 720);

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
        ? WindowState(kind: k, rect: _inside(_defaultRect(k)))
        : state[i].copyWith(minimized: false);
    state = [...state.where((e) => e.kind != k), w];
  }

  Size _effectSize = kFxWindowSize;

  /// Shows the effect window for (insert, slot), on top. [size] is what that
  /// effect opens with; going between effects of one size keeps the user's.
  void openEffect(int insert, int slot, {Size size = kFxWindowSize}) {
    final i = _idx(WindowKind.effect);
    final resize = i < 0 || size != _effectSize;
    _effectSize = size;
    Rect sized(Rect r) => resize ? _inside(r.topLeft & size) : r;
    final w = i < 0
        ? WindowState(kind: WindowKind.effect, rect: sized(_defaultRect(WindowKind.effect)), fx: (insert, slot))
        : WindowState(
            kind: WindowKind.effect,
            rect: state[i].maximized ? state[i].rect : sized(state[i].rect),
            maximized: state[i].maximized,
            restoreRect: state[i].restoreRect == null ? null : sized(state[i].restoreRect!),
            fx: (insert, slot));
    state = [...state.where((e) => e.kind != WindowKind.effect), w];
  }

  /// Shows the synth window for [channel], on top.
  void openSynth(int channel) {
    final i = _idx(WindowKind.synth);
    final w = i < 0
        ? WindowState(kind: WindowKind.synth, rect: _inside(_defaultRect(WindowKind.synth)), channel: channel)
        : WindowState(
            kind: WindowKind.synth,
            rect: state[i].rect,
            maximized: state[i].maximized,
            restoreRect: state[i].restoreRect,
            channel: channel);
    state = [...state.where((e) => e.kind != WindowKind.synth), w];
  }

  Size? _instrumentSize;

  /// Shows the window of instrument channel [channel], on top. [size] is what
  /// that instrument opens with; between two of one size the user's stays.
  void openInstrument(int channel, Size size) {
    final i = _idx(WindowKind.instrument);
    final old = i < 0 ? null : state[i];
    final resize = old == null || size != _instrumentSize;
    _instrumentSize = size;
    Rect sized(Rect r) => resize ? _inside(r.topLeft & size) : r;
    final w = WindowState(
        kind: WindowKind.instrument,
        rect: old != null && old.maximized ? old.rect : sized(old?.rect ?? _defaultRect(WindowKind.instrument)),
        maximized: old?.maximized ?? false,
        restoreRect: old?.restoreRect == null ? null : sized(old!.restoreRect!),
        channel: channel);
    state = [...state.where((e) => e.kind != WindowKind.instrument), w];
  }

  /// Channel shown by the open instrument window, or null.
  int? get instrumentTarget {
    final i = _idx(WindowKind.instrument);
    return i < 0 ? null : state[i].channel;
  }

  /// Shows the Channel settings window for sampler [channel], on top (one
  /// window, retargeted like the synth window; re-click just focuses).
  void openChannelSettings(int channel) {
    final i = _idx(WindowKind.channelSettings);
    final w = i < 0
        ? WindowState(
            kind: WindowKind.channelSettings,
            rect: _inside(_defaultRect(WindowKind.channelSettings)),
            channel: channel)
        : WindowState(
            kind: WindowKind.channelSettings,
            rect: state[i].rect,
            maximized: state[i].maximized,
            restoreRect: state[i].restoreRect,
            channel: channel);
    state = [...state.where((e) => e.kind != WindowKind.channelSettings), w];
  }

  /// Channel shown by the open Channel settings window, or null.
  int? get channelSettingsTarget {
    final i = _idx(WindowKind.channelSettings);
    return i < 0 ? null : state[i].channel;
  }

  /// Shows the automation editor for app automation [id], on top.
  void openAutomation(int id) {
    final i = _idx(WindowKind.automation);
    final w = i < 0
        ? WindowState(kind: WindowKind.automation, rect: _inside(_defaultRect(WindowKind.automation)), channel: id)
        : WindowState(
            kind: WindowKind.automation,
            rect: state[i].rect,
            maximized: state[i].maximized,
            restoreRect: state[i].restoreRect,
            channel: id);
    state = [...state.where((e) => e.kind != WindowKind.automation), w];
  }

  /// Automation shown by the open automation editor, or null.
  int? get automationTarget {
    final i = _idx(WindowKind.automation);
    return i < 0 ? null : state[i].channel;
  }

  /// Channel shown by the open synth window, or null.
  int? get synthTarget {
    final i = _idx(WindowKind.synth);
    return i < 0 ? null : state[i].channel;
  }

  /// (insert, slot) of the open effect window, or null.
  (int, int)? get effectTarget {
    final i = _idx(WindowKind.effect);
    return i < 0 ? null : state[i].fx;
  }

  /// Points the effect window at another slot (no focus change).
  void retargetEffect((int, int) fx) => _update(
      WindowKind.effect,
      (w) => WindowState(
          kind: w.kind,
          rect: w.rect,
          minimized: w.minimized,
          maximized: w.maximized,
          restoreRect: w.restoreRect,
          fx: fx,
          channel: w.channel));

  void toggle(WindowKind k) {
    final i = _idx(k);
    if (i >= 0 && i == state.length - 1 && !state[i].minimized) {
      close(k);
    } else {
      open(k);
    }
  }

  /// Close-button guards: returning false keeps the window open (e.g. the
  /// audio editor asks "Aplicar alterações?").
  final closeGuards = <WindowKind, bool Function()>{};

  /// Title-bar close: runs the kind's guard first.
  void requestClose(WindowKind k) {
    final g = closeGuards[k];
    if (g != null && !g()) return;
    close(k);
  }

  void close(WindowKind k) =>
      state = state.where((w) => w.kind != k).toList();

  /// [r] made to fit in the workspace.
  Rect _inside(Rect r) {
    final w = math.max(kMinWindowSize.width, math.min(r.width, workspace.width));
    final h = math.max(kMinWindowSize.height, math.min(r.height, workspace.height));
    return Rect.fromLTWH(math.max(0, math.min(r.left, workspace.width - w)),
        math.max(0, math.min(r.top, workspace.height - h)), w, h);
  }

  /// Closes every window, but one that asks something first ([closeGuards]) and
  /// the Export window.
  void closeAll({Set<WindowKind> except = const {}}) {
    for (final w in [...state]) {
      if (w.kind != WindowKind.export && !except.contains(w.kind)) requestClose(w.kind);
    }
  }

  /// Side by side, in rows; none larger than it is now.
  void arrange() {
    final shown = [for (final w in state) if (!w.minimized && w.kind != WindowKind.export) w.kind];
    if (shown.isEmpty) return;
    final cols = math.sqrt(shown.length).ceil(), rows = (shown.length / cols).ceil();
    final h = workspace.height / rows;
    for (final (i, k) in shown.indexed) {
      final row = i ~/ cols, inRow = math.min(cols, shown.length - row * cols);
      final w = workspace.width / inRow;
      _place(k, (now) => Rect.fromLTWH((i % cols) * w, row * h, math.max(kMinWindowSize.width, math.min(now.width, w)),
          math.max(kMinWindowSize.height, math.min(now.height, h))));
    }
  }

  void _place(WindowKind k, Rect Function(Rect now) to) => _update(
      k,
      (w) => WindowState(
          kind: k, rect: to(w.maximized ? w.restoreRect ?? w.rect : w.rect), minimized: w.minimized, fx: w.fx, channel: w.channel));

  /// Only these windows, there; the last on top.
  void show(Map<WindowKind, Rect> places) {
    closeAll(except: places.keys.toSet());
    for (final MapEntry(key: k, value: r) in places.entries) {
      open(k);
      _place(k, (_) => _clamped(
          Rect.fromLTWH(r.left, r.top, math.max(r.width, kMinWindowSize.width), math.max(r.height, kMinWindowSize.height)),
          workspace));
    }
  }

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
            kind: k,
            rect: w.restoreRect ?? w.rect,
            minimized: w.minimized,
            fx: w.fx,
            channel: w.channel);
      }
      return WindowState(
        kind: k,
        rect: Offset.zero & workspace,
        minimized: w.minimized,
        maximized: true,
        restoreRect: w.rect,
        fx: w.fx,
        channel: w.channel,
      );
    });
    focus(k);
  }

  /// Windows a smaller workspace moved: where they are and where they were.
  final _moved = <WindowKind, (Rect, Rect)>{};
  Size? _before;

  /// Re-clamps every window after the workspace size changed. One that was all
  /// in sight stays so, and is back in its place once there is room.
  void clampAll(Size workspace) {
    final before = _before ?? workspace;
    _before = this.workspace = workspace;
    state = [
      for (final w in state)
        if (w.maximized)
          w.copyWith(
              rect: Offset.zero & workspace,
              restoreRect: w.restoreRect == null ? null : _refit(w.kind, w.restoreRect!, before))
        else
          w.copyWith(rect: _refit(w.kind, w.rect, before)),
    ];
  }

  Rect _refit(WindowKind k, Rect rect, Size before) {
    final old = _moved.remove(k);
    final back = old != null && old.$1 == rect; // the user left it there
    final want = back ? old.$2 : rect;
    final inSight = back || (want.left >= 0 && want.right <= before.width && want.bottom <= before.height);
    final to = inSight ? _inside(want) : _clamped(want, workspace);
    if (inSight && to != want) _moved[k] = (to, want);
    return to;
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
