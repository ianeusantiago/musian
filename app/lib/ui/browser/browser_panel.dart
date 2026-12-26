import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/app_settings.dart';
import '../../state/browser.dart';
import '../../state/hint.dart';
import '../../state/sample_preview.dart';
import '../../theme/musian_theme.dart';
import '../chrome/pcb_painter.dart';
import 'browser_tree.dart';
import 'preview_footer.dart';
import 'search_field.dart';

const double kBrowserWidth = 210, kBrowserMinWidth = 160, kBrowserMaxWidth = 520;

/// Whether the Browser shows (Alt+F8); remembered.
final browserVisibleProvider =
    Provider<bool>((ref) => ref.watch(appSettingsProvider.select((s) => s.get(kBrowserSettings, 'visible', true))));

/// The Browser: search, tabs, the tree and the preview of the selected file,
/// over the circuit board. Its right edge resizes it.
class BrowserPanel extends ConsumerStatefulWidget {
  const BrowserPanel({super.key, this.actions = const BrowserActions(), this.focusNode});
  final BrowserActions actions;

  /// The keyboard focus of the tree.
  final FocusNode? focusNode;

  @override
  ConsumerState<BrowserPanel> createState() => _BrowserPanelState();
}

class _BrowserPanelState extends ConsumerState<BrowserPanel> {
  final _ownFocus = FocusNode(debugLabel: 'browser');
  FocusNode get _focus => widget.focusNode ?? _ownFocus;
  late final SamplePreview _preview = ref.read(samplePreviewProvider.notifier);
  late final _query = TextEditingController(text: ref.read(browserProvider).query);

  /// While the edge is dragged.
  double? _width;

  @override
  void initState() {
    super.initState();
    _preview;
  }

  @override
  void deactivate() {
    // Hidden: nothing is left to stop it with.
    final preview = _preview;
    Future.microtask(() {
      if (!mounted) preview.stop();
    });
    super.deactivate();
  }

  @override
  void dispose() {
    _ownFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _hint(String? s) {
    final h = ref.read(hintProvider.notifier);
    s == null ? h.clear() : h.show(s);
  }

  Widget _tabs(MusianPalette p, bool dark) {
    final tab = ref.watch(browserProvider.select((s) => s.tab));
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children: [
          for (final t in BrowserTab.values)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: Key('browserTab-${t.name}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => ref.read(browserProvider.notifier).setTab(t),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: t == tab ? p.accent.withValues(alpha: dark ? .5 : .85) : p.contentAlt.withValues(alpha: .6),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(t.label,
                      style: TextStyle(fontSize: 10.5, color: t == tab ? Colors.white : p.text)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final saved = ref.watch(appSettingsProvider.select((s) => s.get(kBrowserSettings, 'width', kBrowserWidth)));
    final width = (_width ?? saved).clamp(kBrowserMinWidth, kBrowserMaxWidth);
    final browser = ref.read(browserProvider.notifier);
    return Container(
      key: const Key('browser'),
      width: width,
      decoration: BoxDecoration(
        color: p.base,
        border: Border(right: BorderSide(color: dark ? p.panel : const Color(0xFFE2E0E8))),
      ),
      child: Stack(
        children: [
          // Circuit board lives only in the sidebar (both themes).
          const Positioned.fill(child: PcbBackground()),
          Positioned.fill(
            child: ColoredBox(color: dark ? const Color(0xB31E1E25) : Colors.white.withValues(alpha: .65)),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
                child: MusianSearchField(
                  fieldKey: const Key('browserSearch'),
                  controller: _query,
                  hint: 'Procurar',
                  onChanged: browser.setQuery,
                  onEscape: () {
                    if (_query.text.isEmpty) return _focus.requestFocus();
                    _query.clear();
                    browser.setQuery('');
                  },
                  onDown: _focus.requestFocus,
                ),
              ),
              _tabs(p, dark),
              Expanded(child: BrowserTree(actions: widget.actions, focusNode: _focus)),
              const PreviewFooter(),
            ],
          ),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 5,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              onEnter: (_) => ref.read(hintProvider.notifier).tip('Arraste: largura do Browser'),
              onExit: (_) => _hint(null),
              child: GestureDetector(
                key: const Key('browserEdge'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) =>
                    setState(() => _width = ((_width ?? width) + d.delta.dx)),
                onHorizontalDragEnd: (_) {
                  if (_width case final w?) {
                    ref
                        .read(appSettingsProvider.notifier)
                        .set(kBrowserSettings, 'width', w.clamp(kBrowserMinWidth, kBrowserMaxWidth).roundToDouble());
                  }
                  setState(() => _width = null);
                },
                onHorizontalDragCancel: () => setState(() => _width = null),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
