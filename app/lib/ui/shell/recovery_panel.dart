import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/autosave.dart';
import '../../theme/musian_theme.dart';
import '../controls/musian_dialog.dart';

/// Offers the work of sessions that crashed. Modal, over the whole shell,
/// until answered; Escape is "Agora não".
class RecoveryLayer extends ConsumerWidget {
  const RecoveryLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offers = ref.watch(autosaveProvider.select((s) => s.offers));
    if (offers.isEmpty) return const SizedBox.shrink();
    return Positioned.fill(
      child: Stack(children: [
        const Positioned.fill(child: AbsorbPointer(child: ColoredBox(color: Color(0x33000000)))),
        _RecoveryPanel(offers),
      ]),
    );
  }
}

class _RecoveryPanel extends ConsumerStatefulWidget {
  const _RecoveryPanel(this.offers);
  final List<RecoveryOffer> offers;

  @override
  ConsumerState<_RecoveryPanel> createState() => _RecoveryPanelState();
}

class _RecoveryPanelState extends ConsumerState<_RecoveryPanel> {
  final _focus = FocusNode(debugLabel: 'recovery');
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The shell already has the focus, so autofocus would not take it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _do(Future<void> Function(Autosave a) f) async {
    if (_busy) return;
    setState(() => _busy = true);
    await f(ref.read(autosaveProvider.notifier));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    void later() => _do((a) => a.later());
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): later},
      child: Focus(
        focusNode: _focus,
        child: MusianDialog(
          key: const Key('recoveryPanel'),
          title: 'Recuperar trabalho não salvo?',
          message: 'O Musian não foi fechado normalmente. A recuperação abre uma cópia: '
              'o arquivo original não é alterado.',
          actions: [('Agora não', later)],
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: SingleChildScrollView(
              child: Column(children: [
                for (final o in widget.offers)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(o.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w600, color: p.text)),
                          Text('Cópia de ${formatCopyTime(o.time)}',
                              style: TextStyle(fontSize: 11, color: p.textMuted)),
                          if (o.projectPath case final path?)
                            Text(path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: p.textMuted)),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      DialogButton(label: 'Recuperar', primary: true, onTap: () => _do((a) => a.recover(o))),
                      const SizedBox(width: 6),
                      DialogButton(label: 'Descartar', primary: false, onTap: () => _do((a) => a.discard(o))),
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
