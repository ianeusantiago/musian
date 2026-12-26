import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/playlist_view.dart';
import '../../state/project_state.dart';
import '../../state/track_commands.dart';
import '../../theme/musian_theme.dart';
import 'clip_view.dart';
import 'grid.dart';
import 'track_menu.dart';

/// Left-hand lane header: colour strip, double-click-to-rename name, mute LED
/// (click = mute, Ctrl+click / right-click = solo).
class TrackHeader extends ConsumerStatefulWidget {
  const TrackHeader({super.key, required this.index, required this.track});
  final int index;
  final TrackModel track;

  @override
  ConsumerState<TrackHeader> createState() => _TrackHeaderState();
}

class _TrackHeaderState extends ConsumerState<TrackHeader> {
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  final _fieldKey = GlobalKey();
  final _menu = MenuController();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (_editing && !_focus.hasFocus) _finish(true);
    });
  }

  @override
  void dispose() {
    _unroute();
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startEdit() {
    _ctl.text = widget.track.name;
    _ctl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _ctl.text.length,
    );
    _routed = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  // A global route (not onTapOutside) so clicks on the playlist surface count too.
  void _onPointer(PointerEvent e) {
    if (e is! PointerDownEvent) return;
    final box = _fieldKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    if (!(Offset.zero & box.size).contains(box.globalToLocal(e.position))) {
      _finish(true);
    }
  }

  bool _routed = false;

  void _unroute() {
    if (!_routed) return;
    _routed = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
  }

  void _finish(bool commit) {
    if (!_editing) return;
    _unroute();
    final name = _ctl.text.trim();
    setState(() => _editing = false);
    if (commit && name.isNotEmpty) {
      ref
          .read(historyProvider.notifier)
          .run(RenameTrackCommand(widget.track.id, name));
    }
  }

  /// Click: this track; Ctrl: toggle; Shift: range. A right-click on a
  /// selected track keeps the selection (its menu acts on it).
  void _select(PointerDownEvent e) {
    final v = ref.read(playlistViewProvider.notifier);
    final id = widget.track.id;
    if (e.buttons == kSecondaryButton && ref.read(playlistViewProvider).trackSelection.contains(id)) return;
    final tracks = ref.read(projectProvider).tracks;
    final kb = HardwareKeyboard.instance;
    v.clickTrack(id, [for (var i = 0; i < tracks.length; i++) if (!trackHidden(tracks, i)) tracks[i].id],
        toggle: kb.isControlPressed, range: kb.isShiftPressed);
  }

  void _ledDown(PointerDownEvent e) {
    final h = ref.read(historyProvider.notifier);
    final solo =
        e.buttons == kSecondaryButton ||
        HardwareKeyboard.instance.isControlPressed;
    h.run(
      solo
          ? ToggleSoloCommand(widget.track.id)
          : ToggleMuteCommand(widget.track.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final t = widget.track;
    final i = widget.index;
    final style = TextStyle(fontSize: 11, color: p.text);
    final lit = t.solo || !t.mute;
    final ledColor = t.solo ? p.solo : (t.mute ? p.ledOff : p.ledOn);
    final isParent = ref.watch(projectProvider.select((m) => m.tracks.any((x) => x.group == t.id)));
    final picked = ref.watch(playlistViewProvider.select((v) => v.trackSelection.contains(t.id)));
    return Container(
      width: kLaneLabelWidth,
      height: kLaneHeight,
      color: picked ? p.accent.withValues(alpha: .18) : Colors.transparent, // same tree: keeps the double click
      child: Row(
        children: [
          Container(
            width: 4,
            color: p.trackStrip[t.colorIndex % p.trackStrip.length],
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _editing
                ? CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape): () =>
                          _finish(false),
                    },
                    child: KeyedSubtree(
                      key: _fieldKey,
                      child: EditableText(
                        key: Key('trackNameField$i'),
                        controller: _ctl,
                        focusNode: _focus,
                        style: style,
                        cursorColor: p.accent,
                        backgroundCursorColor: Colors.transparent,
                        selectionColor: p.accent.withValues(alpha: .35),
                        maxLines: 1,
                        onSubmitted: (_) => _finish(true),
                      ),
                    ),
                  )
                : MenuAnchor(
                    controller: _menu,
                    menuChildren: trackMenuItems(context, ref, t, _startEdit),
                    child: MouseRegion(
                      onEnter: (_) => ref.read(hintProvider.notifier).tip(
                          'Ctrl / Shift+clique: selecionar pistas  |  Shift+G: agrupar  |  clique direito: menu'),
                      onExit: (_) => ref.read(hintProvider.notifier).clear(),
                      child: Listener(
                      onPointerDown: _select,
                      child: GestureDetector(
                      key: Key('trackName$i'),
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: _startEdit,
                      onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
                      child: Row(
                        children: [
                          if (t.group != 0) const SizedBox(width: 8),
                          if (isParent)
                            GestureDetector(
                              key: Key('trackCollapse$i'),
                              onTap: () => ref.read(historyProvider.notifier).run(SetTrackPropsCommand(
                                  t.id, t.collapsed ? 'Expand group' : 'Collapse group',
                                  collapsed: !t.collapsed)),
                              child: Icon(t.collapsed ? Icons.arrow_right : Icons.arrow_drop_down,
                                  size: 14, color: p.textMuted),
                            ),
                          Expanded(
                            child: Text(
                              t.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style,
                            ),
                          ),
                          if (t.locked)
                            Icon(Icons.lock, key: Key('trackLocked$i'), size: 11, color: p.textMuted),
                        ],
                      ),
                    ),
                    ),
                    ),
                  ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => ref
                .read(hintProvider.notifier)
                .tip('Clique: mudo  |  Ctrl+clique ou botão direito: solo'),
            onExit: (_) => ref.read(hintProvider.notifier).clear(),
            child: Listener(
              key: Key('trackLed$i'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: _ledDown,
              child: SizedBox(
                width: 24,
                height: kLaneHeight,
                child: Center(
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ledColor,
                      boxShadow: lit
                          ? [
                              BoxShadow(
                                color: ledColor.withValues(alpha: .6),
                                blurRadius: 4,
                              ),
                            ]
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
        ],
      ),
    );
  }
}
