import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/markers.dart';
import '../../state/playlist_view.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

const double kMarkerStripHeight = 16;

/// Common signatures offered by the marker menu.
const kMarkerSignatures = [(2, 4), (3, 4), (4, 4), (5, 4), (6, 8), (7, 8), (9, 8), (12, 8)];

/// Marker row above the ruler (FL §9.3): double-click jumps, right-click
/// renames / changes the type / deletes. Local x = time axis px.
class MarkerStrip extends ConsumerWidget {
  const MarkerStrip({super.key, required this.width});
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final markers = ref.watch(markersProvider);
    final ppb = ref.watch(playlistViewProvider.select((v) => v.pxPerBeat));
    return Container(
      width: width,
      height: kMarkerStripHeight,
      color: dark ? const Color(0xFF1C1C22) : p.panel,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          for (final m in markers)
            Positioned(
              left: m.tick / kTicksPerBeat * ppb,
              top: 0,
              height: kMarkerStripHeight,
              child: _MarkerFlag(key: Key('marker${m.id}'), marker: m),
            ),
        ],
      ),
    );
  }
}

class _MarkerFlag extends ConsumerStatefulWidget {
  const _MarkerFlag({super.key, required this.marker});
  final Marker marker;

  @override
  ConsumerState<_MarkerFlag> createState() => _MarkerFlagState();
}

class _MarkerFlagState extends ConsumerState<_MarkerFlag> {
  final _menu = MenuController();
  final _ctl = TextEditingController();
  final _focus = FocusNode();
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
    _ctl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Markers get _m => ref.read(markersProvider.notifier);

  void _rename() {
    _ctl.text = widget.marker.name;
    _ctl.selection = TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  void _finish(bool commit) {
    if (!_editing) return;
    setState(() => _editing = false);
    if (commit) _m.rename(widget.marker.id, _ctl.text);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final m = widget.marker;
    final color = switch (m.type) {
      MarkerType.section => p.accent,
      MarkerType.timeSig => p.textMuted,
      MarkerType.loopStart || MarkerType.loopEnd => p.ledOn,
    };
    final style = TextStyle(fontSize: 9, color: p.text, height: 1.2);
    final id = m.id;
    return MenuAnchor(
      controller: _menu,
      menuChildren: [
        MenuItemButton(key: const Key('markerRename'), onPressed: _rename, child: const Text('Renomear')),
        MenuItemButton(
          leadingIcon: MenuMark.radio(m.type == MarkerType.section),
          onPressed: () => _m.setType(id, MarkerType.section),
          child: Text(MarkerType.section.label),
        ),
        SubmenuButton(
          menuChildren: [
            for (final (n, d) in kMarkerSignatures)
              MenuItemButton(
                key: Key('markerSig$n-$d'),
                leadingIcon: MenuMark.radio(m.type == MarkerType.timeSig && m.num == n && m.den == d),
                onPressed: () => _m.setType(id, MarkerType.timeSig, num: n, den: d),
                child: Text('$n/$d'),
              ),
          ],
          child: Text(MarkerType.timeSig.label),
        ),
        MenuItemButton(
          leadingIcon: MenuMark.radio(m.type == MarkerType.loopStart),
          onPressed: () => _m.setType(id, MarkerType.loopStart),
          child: Text(MarkerType.loopStart.label),
        ),
        MenuItemButton(
          leadingIcon: MenuMark.radio(m.type == MarkerType.loopEnd),
          onPressed: () => _m.setType(id, MarkerType.loopEnd),
          child: Text(MarkerType.loopEnd.label),
        ),
        MenuItemButton(key: const Key('markerDelete'), onPressed: () => _m.delete(id), child: const Text('Apagar')),
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => ref
            .read(hintProvider.notifier)
            .show('Marcador: duplo clique vai até ele  |  clique direito: renomear, tipo, apagar'),
        onExit: (_) => ref.read(hintProvider.notifier).clear(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () => _m.jump(id),
          onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
          child: Container(
            padding: const EdgeInsets.only(left: 3, right: 4),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: color, width: 2)),
              color: color.withValues(alpha: .18),
            ),
            alignment: Alignment.centerLeft,
            child: _editing
                ? SizedBox(
                    width: 90,
                    child: CallbackShortcuts(
                      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _finish(false)},
                      child: EditableText(
                        key: const Key('markerNameField'),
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
                : Text(m.label, maxLines: 1, style: style),
          ),
        ),
      ),
    );
  }
}
