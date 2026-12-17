import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import '../../theme/settings.dart';
import '../chrome/glass_panel.dart';
import '../windows/window_manager.dart';

const double kMenuBarHeight = 26;

/// Glass top menu (mockup v4 `.menubar`): wordmark plus FL-ordered menus.
class ShellMenuBar extends ConsumerWidget {
  const ShellMenuBar({super.key, required this.onImport, required this.onFocusPlaylist});

  final VoidCallback onImport;
  final VoidCallback onFocusPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final wm = ref.read(windowManagerProvider.notifier);
    const soon = [MenuItemButton(onPressed: null, child: Text('em breve'))];
    return SizedBox(
      height: kMenuBarHeight,
      child: GlassPanel(
        child: BarScroll(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Text(
                  'MUSIAN',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(width: 4),
                _Menu('Arquivo', [
                  MenuItemButton(
                    onPressed: onImport,
                    shortcut: const SingleActivator(LogicalKeyboardKey.keyO, control: true),
                    child: const Text('Importar áudio…'),
                  ),
                ]),
                const _Menu('Editar', soon),
                _Menu('Adicionar', [
                  MenuItemButton(onPressed: onImport, child: const Text('Sample de áudio…')),
                ]),
                const _Menu('Patterns', soon),
                _Menu('Ver', [
                  MenuItemButton(
                    onPressed: onFocusPlaylist,
                    shortcut: const SingleActivator(LogicalKeyboardKey.f5),
                    child: const Text('Playlist'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.channelRack),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f6),
                    child: const Text('Channel Rack'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.pianoRoll),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f7),
                    child: const Text('Piano Roll'),
                  ),
                  MenuItemButton(
                    onPressed: () => wm.toggle(WindowKind.mixer),
                    shortcut: const SingleActivator(LogicalKeyboardKey.f9),
                    child: const Text('Mixer'),
                  ),
                ]),
                _Menu('Opções', [
                  for (final id in MusianThemeId.values)
                    RadioMenuButton<MusianThemeId>(
                      value: id,
                      groupValue: settings.themeId,
                      onChanged: (v) => ref.read(settingsProvider.notifier).setTheme(v!),
                      child: Text(id.displayName),
                    ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                    child: Text(
                      'Intensidade do vidro',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 220,
                    child: Slider(
                      value: settings.glassIntensity,
                      onChanged: ref.read(settingsProvider.notifier).setGlassIntensity,
                    ),
                  ),
                  CheckboxMenuButton(
                    value: settings.stretchSamplesToBpm,
                    onChanged: (v) =>
                        ref.read(settingsProvider.notifier).setStretchSamplesToBpm(v ?? false),
                    child: const Text('Ajustar samples ao BPM do projeto'),
                  ),
                ]),
                const _Menu('Ferramentas', soon),
                const _Menu('Ajuda', soon),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.label, this.items);
  final String label;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: items,
    builder: (context, ctl, _) => InkWell(
      onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            letterSpacing: .3,
            shadows: [Shadow(color: Color(0x991E003C), offset: Offset(0, 1), blurRadius: 2)],
          ),
        ),
      ),
    ),
  );
}

/// Lays [child] out at least as wide as the bar; scrolls instead of
/// overflowing when the window is narrower than the content.
class BarScroll extends StatelessWidget {
  const BarScroll({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: c.maxWidth, minHeight: c.maxHeight),
        child: child,
      ),
    ),
  );
}
