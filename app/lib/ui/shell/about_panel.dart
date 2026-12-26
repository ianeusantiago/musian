import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import '../../version.dart';
import '../settings/controls.dart';
import 'shell_panel.dart';

class AboutPanel extends ConsumerWidget {
  const AboutPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final muted = TextStyle(fontSize: 12, color: p.textMuted);
    return Column(
      key: const Key('aboutPanel'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 8),
        Text('MUSIAN',
            style: TextStyle(fontSize: 22, letterSpacing: 5, fontWeight: FontWeight.w700, color: p.text)),
        const SizedBox(height: 6),
        Text('Versão $kMusianVersion', style: musianMono.copyWith(fontSize: 12, color: p.textMuted)),
        const SizedBox(height: 14),
        Text('Estúdio para criar, gravar e mixar música no Windows.', textAlign: TextAlign.center, style: muted),
        const SizedBox(height: 4),
        Text('Fonte dos números: JetBrains Mono (licença OFL).', textAlign: TextAlign.center, style: muted),
        const SizedBox(height: 16),
        SettingButton('Fechar', onTap: () => ref.read(shellPanelProvider.notifier).close()),
      ],
    );
  }
}
