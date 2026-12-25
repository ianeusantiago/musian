import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/templates.dart';
import '../../theme/musian_theme.dart';
import '../../theme/settings.dart';
import 'controls.dart';

/// Undo levels go up in steps that grow with them.
int _undoStep(int from, int by) {
  final size = from < 100 || (from == 100 && by < 0) ? 10 : 50;
  return by > 0 ? (from ~/ size + 1) * size : ((from - 1) ~/ size) * size;
}

class GeneralTab extends ConsumerWidget {
  const GeneralTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final s = ref.watch(settingsProvider);
    final set = ref.read(settingsProvider.notifier);
    final templates = ref.watch(templatesProvider);
    final found = templates.any((t) => t.name == s.startTemplate);
    void scale(double by) => set.setUiScale(s.uiScale + by);
    Widget value(String text, double width) => SizedBox(
          width: width,
          child: Text(text, textAlign: TextAlign.center, style: musianMono.copyWith(fontSize: 12, color: p.text)),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingGroup('Aparência', [
        SettingRow(
          'Tema',
          Wrap(spacing: 4, children: [
            for (final id in MusianThemeId.values)
              SettingButton(id.displayName,
                  key: Key('set-theme-${id.name}'), selected: s.themeId == id, onTap: () => set.setTheme(id)),
          ]),
        ),
        SettingRow(
          'Vidro',
          SettingSlider(
            key: const Key('set-glass'),
            value: s.glassIntensity,
            min: 0,
            max: 1,
            step: .05,
            text: '${(s.glassIntensity * 100).round()}%',
            onChanged: set.setGlassIntensity,
          ),
        ),
        // Buttons: with a slider its place would move under the mouse.
        SettingRow(
          'Tamanho da interface',
          Row(mainAxisSize: MainAxisSize.min, children: [
            SettingButton('−', key: const Key('set-scale-down'), onTap: s.uiScale > kMinUiScale ? () => scale(-.05) : null),
            value('${(s.uiScale * 100).round()}%', 52),
            SettingButton('+', key: const Key('set-scale-up'), onTap: s.uiScale < kMaxUiScale ? () => scale(.05) : null),
            const SizedBox(width: 8),
            SettingButton('100%', key: const Key('set-scale-reset'), onTap: () => set.setUiScale(1)),
          ]),
        ),
        SettingRow(
          'Movimento',
          SettingSwitch(
              key: const Key('set-animations'),
              value: s.animations,
              label: 'Animar as janelas',
              onChanged: set.setAnimations),
        ),
        SettingRow(
          'Dicas',
          SettingSwitch(
              key: const Key('set-hints'),
              value: s.hints,
              label: 'Mostrar o que está sob o mouse',
              hint: 'As mensagens do Musian aparecem sempre',
              onChanged: set.setHints),
        ),
      ]),
      SettingGroup('Trabalho', [
        SettingRow(
          'Níveis de desfazer',
          SettingFocus(
            key: const Key('set-undo'),
            clickable: false,
            onStep: (d) => set.setUndoLevels(_undoStep(s.undoLevels, d)),
            builder: (_, _, _) => Row(mainAxisSize: MainAxisSize.min, children: [
              _Arrow('−', () => set.setUndoLevels(_undoStep(s.undoLevels, -1))),
              value('${s.undoLevels}', 52),
              _Arrow('+', () => set.setUndoLevels(_undoStep(s.undoLevels, 1))),
            ]),
          ),
        ),
        SettingRow(
          'Começar com',
          Wrap(spacing: 4, runSpacing: 4, children: [
            SettingButton('Projeto vazio',
                key: const Key('set-start-empty'),
                selected: s.startWith == StartWith.empty,
                onTap: () => set.setStartWith(StartWith.empty)),
            SettingButton('Último projeto',
                key: const Key('set-start-last'),
                selected: s.startWith == StartWith.last,
                onTap: () => set.setStartWith(StartWith.last)),
            SettingButton('Modelo',
                key: const Key('set-start-template'),
                selected: s.startWith == StartWith.template,
                onTap: templates.isEmpty
                    ? null
                    : () => set.setStartWith(StartWith.template, template: found ? null : templates.first.name)),
          ]),
          note: s.startWith == StartWith.template
              ? SettingSelect<String>(
                  key: const Key('set-template'),
                  value: s.startTemplate,
                  text: found ? s.startTemplate : '${s.startTemplate} (não encontrado)',
                  items: [for (final t in templates) (t.name, t.name)],
                  onChanged: (n) => set.setStartWith(StartWith.template, template: n),
                )
              : templates.isEmpty
                  ? const SettingNote('Para começar com um modelo, salve um em Arquivo > Salvar como modelo.')
                  : null,
        ),
      ]),
    ]);
  }
}

/// Mouse-only half of a value that takes the arrows itself.
class _Arrow extends StatelessWidget {
  const _Arrow(this.label, this.onTap);
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ExcludeFocus(child: SettingButton(label, onTap: onTap));
}
