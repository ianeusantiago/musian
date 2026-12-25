import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/note_recording.dart';
import '../../state/notes.dart';
import '../../state/recording.dart';
import '../../state/typing_piano.dart';
import '../../theme/musian_theme.dart';
import '../controls/desktop_menu.dart';
import '../controls/musian_dialog.dart';
import '../controls/prompts.dart';
import '../settings/midi_tab.dart';

/// The MIDI settings in a window of their own.
Future<void> showMidiSettings(BuildContext context) => showMusianDialog<void>(
    context,
    (ctx) => MusianDialog(
          title: 'Configurações MIDI',
          message: 'Os aparelhos tocam o canal selecionado.',
          actions: [('Fechar', () => Navigator.of(ctx).pop())],
          child: const Padding(padding: EdgeInsets.only(top: 10), child: MidiTab()),
        ));

/// Right-click menu of the Record button [child]: what is recorded, and how.
class RecordMenu extends ConsumerStatefulWidget {
  const RecordMenu({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<RecordMenu> createState() => _RecordMenuState();
}

class _RecordMenuState extends ConsumerState<RecordMenu> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(noteRecordingProvider);
    final n = ref.read(noteRecordingProvider.notifier);
    final countIn = ref.watch(recordingProvider.select((r) => r.countIn));
    Widget item(String key, String text, Widget mark, VoidCallback onTap, {MenuSerializableShortcut? shortcut}) =>
        MenuItemButton(
          key: Key(key),
          leadingIcon: mark,
          closeOnActivate: false,
          shortcut: shortcut,
          onPressed: onTap,
          child: Text(text),
        );
    return MenuAnchor(
      controller: _menu,
      menuChildren: [
        const MenuCaption('Gravar'),
        item('recNotes', 'Notas', MenuMark.check(s.notes), () => n.setKinds(notes: !s.notes)),
        item('recAutomation', 'Automação', MenuMark.check(s.automation), () => n.setKinds(automation: !s.automation)),
        item('recAudio', 'Áudio', MenuMark.check(s.audio), () => n.setKinds(audio: !s.audio)),
        const MenuCaption('Notas'),
        item('recMerge', 'Mesclar com o que já existe', MenuMark.radio(!s.replace), () => n.setReplace(false)),
        item('recReplace', 'Substituir o trecho gravado', MenuMark.radio(s.replace), () => n.setReplace(true)),
        SubmenuButton(
          key: const Key('recQuantize'),
          leadingIcon: const SizedBox(width: 14),
          menuChildren: [
            for (final (ticks, name) in kQuantizeGrids)
              item('recQuantize-$ticks', name, MenuMark.radio(s.quantize == ticks), () => n.setQuantize(ticks)),
          ],
          child: Text('Quantizar ao gravar: ${kQuantizeGrids.firstWhere((g) => g.$1 == s.quantize).$2}'),
        ),
        const MenuSeparator(),
        item('recWait', 'Esperar tocar', MenuMark.check(s.wait), () => n.setWait(!s.wait),
            shortcut: const SingleActivator(LogicalKeyboardKey.keyI, control: true, shift: true)),
        item('recCountIn', 'Contagem', MenuMark.check(countIn), ref.read(recordingProvider.notifier).toggleCountIn),
        item('recLoop', 'Gravar em loop', MenuMark.check(s.loop), () => n.setLoop(!s.loop)),
      ],
      child: GestureDetector(
        onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
        child: widget.child,
      ),
    );
  }
}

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
          leadingIcon: const SizedBox(width: 14),
          onPressed: () => n.octave(1),
          closeOnActivate: false,
          child: const Text('Oitava acima  ( = )'),
        ),
        MenuItemButton(
          leadingIcon: const SizedBox(width: 14),
          onPressed: () => n.octave(-1),
          closeOnActivate: false,
          child: const Text('Oitava abaixo  ( - )'),
        ),
        const MenuSeparator(),
        MenuItemButton(
          key: const Key('midiSettings'),
          leadingIcon: const SizedBox(width: 14),
          onPressed: () => showMidiSettings(context),
          child: const Text('Configurações MIDI…'),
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
