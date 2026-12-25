import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/notes.dart';
import '../../state/typing_piano.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';

/// Toolbar button of the PC keyboard as a piano (Ctrl+T): filled and named
/// while on. Right-click: its options.
class TypingPianoButton extends ConsumerStatefulWidget {
  const TypingPianoButton({super.key});

  @override
  ConsumerState<TypingPianoButton> createState() => _TypingPianoButtonState();
}

class _TypingPianoButtonState extends ConsumerState<TypingPianoButton> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(typingPianoProvider);
    final n = ref.read(typingPianoProvider.notifier);
    final accent = Theme.of(context).extension<MusianPalette>()!.accent;
    return MenuAnchor(
      controller: _menu,
      menuChildren: [
        const MenuCaption('Teclado do PC (Ctrl+T)'),
        MenuItemButton(
          key: const Key('typingScaleLock'),
          leadingIcon: MenuMark.check(s.scaleLock),
          onPressed: () => n.setScaleLock(!s.scaleLock),
          child: const Text('Travar na escala do Piano Roll'),
        ),
        MenuItemButton(
          onPressed: () => n.octave(1),
          closeOnActivate: false,
          child: const Text('Oitava acima  ( = )'),
        ),
        MenuItemButton(
          onPressed: () => n.octave(-1),
          closeOnActivate: false,
          child: const Text('Oitava abaixo  ( - )'),
        ),
      ],
      child: GestureDetector(
        key: const Key('typingPiano'),
        onTap: n.toggle,
        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: s.on ? accent : Colors.white.withValues(alpha: .22),
            border: Border.all(color: s.on ? Colors.white : Colors.transparent, width: 1.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.piano, size: 16, color: Colors.white),
              if (s.on) ...[
                const SizedBox(width: 5),
                Text('Teclado ${noteName(s.base)}',
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
