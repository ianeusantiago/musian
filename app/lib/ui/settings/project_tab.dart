import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/markers.dart';
import '../../state/project_info.dart';
import '../../state/project_state.dart';
import 'controls.dart';

String _bpm(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

/// What is saved in the project; every change is an undo step.
class ProjectTab extends ConsumerWidget {
  const ProjectTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(projectInfoProvider);
    final infos = ref.read(projectInfoProvider.notifier);
    final bpm = ref.watch(projectProvider.select((s) => s.bpm));
    ref.watch(markersProvider);
    final marks = ref.read(markersProvider.notifier);
    final (num, den) = marks.startSignature;
    Widget text(InfoField f, String label, {int lines = 1}) => SettingRow(
          label,
          SettingText(
            fieldKey: Key('set-${f.name}'),
            text: info.of(f),
            lines: lines,
            maxLength: lines > 1 ? 5000 : 200,
            onChanged: (v) => infos.edit(f, v),
            onDone: (_) => infos.endEdit(),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingGroup('Sobre a música', [
        text(InfoField.title, 'Título'),
        text(InfoField.author, 'Autor'),
        text(InfoField.genre, 'Gênero'),
        text(InfoField.comments, 'Comentários', lines: 4),
      ]),
      SettingGroup('Tempo', [
        SettingRow(
          'BPM',
          SettingText(
            fieldKey: const Key('set-bpm'),
            text: _bpm(bpm),
            width: 80,
            maxLength: 8,
            onDone: (v) {
              final to = double.tryParse(v.trim().replaceAll(',', '.'));
              if (to != null) ref.read(projectProvider.notifier).setBpmUndoable(to);
            },
          ),
          note: const SettingNote('De 10 a 522'),
        ),
        SettingRow(
          'Compasso',
          Row(mainAxisSize: MainAxisSize.min, children: [
            SettingSelect<int>(
              key: const Key('set-sig-num'),
              value: num,
              text: '$num',
              items: [for (var i = 1; i <= 32; i++) (i, '$i')],
              onChanged: (v) => marks.setStartSignature(v, den),
            ),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 6), child: Text('/')),
            SettingSelect<int>(
              key: const Key('set-sig-den'),
              value: den,
              text: '$den',
              items: [for (final d in const [1, 2, 4, 8, 16, 32]) (d, '$d')],
              onChanged: (v) => marks.setStartSignature(num, v),
            ),
          ]),
          note: const SettingNote('O do começo da música; os marcadores mudam no meio dela.'),
        ),
      ]),
      SettingGroup('Som', [
        SettingRow(
          'Lei de pan',
          Wrap(spacing: 4, children: [
            for (final l in PanLaw.values)
              SettingButton(l.label,
                  key: Key('set-pan-${l.name}'), selected: info.panLaw == l, onTap: () => infos.setPanLaw(l)),
          ]),
          note: const SettingNote('No centro o som é o mesmo; nos lados, Triangular é mais forte.'),
        ),
      ]),
    ]);
  }
}
