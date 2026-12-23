import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/hint.dart';
import '../../state/mixer.dart';
import '../../state/preset_store.dart';
import '../../theme/musian_theme.dart';
import 'effect_window.dart';

/// ‹ › in the effect window's header: the previous / next saved preset of the
/// effect, by name, from the one its values match. Each is one undo step.
class EffectPresetArrows extends ConsumerStatefulWidget {
  const EffectPresetArrows({super.key});

  @override
  ConsumerState<EffectPresetArrows> createState() => _EffectPresetArrowsState();
}

class _EffectPresetArrowsState extends ConsumerState<EffectPresetArrows> {
  bool _busy = false;

  Future<void> _step(int dir) async {
    final t = ref.read(effectWindowTargetProvider);
    if (_busy || t == null) return;
    final (i, k) = t;
    final type = ref.read(mixerProvider)[i].slots[k].type;
    if (type == 0) return;
    _busy = true;
    try {
      final found = await ref.read(presetStoreProvider).list(PresetKind.effect, fxPresetType(type));
      if (!mounted || ref.read(effectWindowTargetProvider) != t) return;
      final hint = ref.read(hintProvider.notifier);
      if (found.isEmpty) return hint.show('Nenhum preset salvo para este efeito');
      final now = ref.read(mixerProvider)[i].slots[k].state;
      final at = found.indexWhere((x) => fxStateOf(x, type) == now);
      final n = found.length;
      final next = found[at < 0 ? (dir > 0 ? 0 : n - 1) : (at + dir) % n];
      ref.read(mixerProvider.notifier).loadFxState(i, k, type, fxStateOf(next, type)!);
      hint.show('Preset: ${next.name}');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    Widget arrow(Key key, IconData icon, String hint, int dir) => MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => ref.read(hintProvider.notifier).show(hint),
          onExit: (_) => ref.read(hintProvider.notifier).clear(),
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: () => _step(dir),
            child: SizedBox(width: 18, height: 20, child: Icon(icon, size: 14, color: p.text)),
          ),
        );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      arrow(const Key('fxPresetPrev'), Icons.chevron_left, 'Preset anterior', -1),
      arrow(const Key('fxPresetNext'), Icons.chevron_right, 'Próximo preset', 1),
      const SizedBox(width: 6),
    ]);
  }
}
