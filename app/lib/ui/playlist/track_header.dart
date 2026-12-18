import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/history.dart';
import '../../state/project_state.dart';
import '../../state/track_commands.dart';
import '../../theme/musian_theme.dart';
import 'clip_view.dart';
import 'grid.dart';

const _strip = [Color(0xFF8B5CC8), Color(0xFF3C9AC4), Color(0xFFE0702F), Color(0xFF4FA85C)];
const _ledOn = Color(0xFF3DDC84);
const _solo = Color(0xFFFFB020);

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
  bool _editing = false;

  @override
  void dispose() {
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startEdit() {
    _ctl.text = widget.track.name;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _finish(bool commit) {
    if (!_editing) return;
    final name = _ctl.text.trim();
    setState(() => _editing = false);
    if (commit && name.isNotEmpty) {
      ref.read(historyProvider.notifier).run(RenameTrackCommand(widget.track.id, name));
    }
  }

  void _ledDown(PointerDownEvent e) {
    final h = ref.read(historyProvider.notifier);
    final solo = e.buttons == kSecondaryButton || HardwareKeyboard.instance.isControlPressed;
    h.run(solo ? ToggleSoloCommand(widget.track.id) : ToggleMuteCommand(widget.track.id));
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final t = widget.track;
    final i = widget.index;
    final style = TextStyle(fontSize: 11, color: p.text);
    final ledColor = t.solo ? _solo : (t.mute ? p.textMuted.withValues(alpha: .35) : _ledOn);
    return SizedBox(
      width: kLaneLabelWidth,
      height: kLaneHeight,
      child: Row(
        children: [
          Container(width: 4, color: _strip[t.colorIndex % _strip.length]),
          const SizedBox(width: 6),
          Expanded(
            child: _editing
                ? CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false),
                    },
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
                      onTapOutside: (_) => _finish(false),
                    ),
                  )
                : GestureDetector(
                    key: Key('trackName$i'),
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: _startEdit,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                    ),
                  ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => ref
                .read(hintProvider.notifier)
                .show('Click: mute  |  Ctrl+click or right-click: solo'),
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
                      boxShadow: ledColor == _ledOn || ledColor == _solo
                          ? [BoxShadow(color: ledColor.withValues(alpha: .6), blurRadius: 4)]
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
