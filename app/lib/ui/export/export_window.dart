import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/export.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart';

/// Modal Export window (Ctrl+R): a barrier over the whole shell, so nothing
/// in the project can be edited while it is open (the engine adopts edits
/// published during an export).
class ExportLayer extends ConsumerWidget {
  const ExportLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(windowManagerProvider.select((l) => l.any((w) => w.kind == WindowKind.export)));
    if (!open) return const SizedBox.shrink();
    return Positioned.fill(
      child: Stack(children: [
        const Positioned.fill(
          child: AbsorbPointer(child: ColoredBox(color: Color(0x33000000))),
        ),
        const Center(child: ExportWindow()),
      ]),
    );
  }
}

class ExportWindow extends ConsumerWidget {
  const ExportWindow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final st = ref.watch(exportProvider);
    final n = ref.read(exportProvider.notifier);
    // Range default follows the Playlist.
    ref.watch(projectHasClipsProvider);
    final o = n.effectiveOptions;
    final run = st.running;
    final busy = st.busy;
    // Read the latest options at tap time (several taps may land in one frame).
    void set(ExportOptions Function(ExportOptions) f) => n.setOptions(f(ref.read(exportProvider).options));
    void close() {
      if (!busy) ref.read(windowManagerProvider.notifier).close(WindowKind.export);
    }

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: Focus(
        autofocus: true,
        child: Container(
          key: const Key('exportWindow'),
          width: 420,
          decoration: BoxDecoration(
            color: p.panel,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: p.gridLine),
            boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))],
          ),
          child: DefaultTextStyle(
            style: TextStyle(fontSize: 12, color: p.text),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 28,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.gridLine))),
                  child: Row(children: [
                    Expanded(
                      child: Text('Exportar', style: TextStyle(fontWeight: FontWeight.w600, color: p.text)),
                    ),
                    _Flat(
                      key: const Key('export-close'),
                      label: '✕',
                      enabled: !busy,
                      onTap: close,
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Row('Formato', [
                        _Choice('export-format-16', 'WAV 16-bit', o.format == ExportFormat.pcm16, !busy,
                            () => set((x) => x.copyWith(format: ExportFormat.pcm16))),
                        _Choice('export-format-24', '24-bit', o.format == ExportFormat.pcm24, !busy,
                            () => set((x) => x.copyWith(format: ExportFormat.pcm24))),
                        _Choice('export-format-32', '32-bit float', o.format == ExportFormat.float32, !busy,
                            () => set((x) => x.copyWith(format: ExportFormat.float32))),
                      ]),
                      _Row('Canais', [
                        _Choice('export-stereo', 'Estéreo', o.stereo, !busy, () => set((x) => x.copyWith(stereo: true))),
                        _Choice('export-mono', 'Mono', !o.stereo, !busy, () => set((x) => x.copyWith(stereo: false))),
                      ]),
                      _Row('Intervalo', [
                        _Choice('export-range-song', 'Música', o.range == ExportRange.song, !busy,
                            () => set((x) => x.copyWith(range: ExportRange.song))),
                        _Choice('export-range-pattern', 'Pattern', o.range == ExportRange.pattern, !busy,
                            () => set((x) => x.copyWith(range: ExportRange.pattern))),
                      ]),
                      _Row('Final', [
                        _Choice('export-tail-leave', 'Deixar o som acabar', o.tail == ExportTail.leave, !busy,
                            () => set((x) => x.copyWith(tail: ExportTail.leave))),
                        _Choice('export-tail-cut', 'Cortar', o.tail == ExportTail.cut, !busy,
                            () => set((x) => x.copyWith(tail: ExportTail.cut))),
                      ]),
                      _Row('', [
                        _Choice('export-split', 'Separar faixas do Mixer', o.split, !busy,
                            () => set((x) => x.copyWith(split: !x.split))),
                      ]),
                      const SizedBox(height: 10),
                      Row(children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: SizedBox(
                              height: 6,
                              child: LinearProgressIndicator(
                                key: const Key('export-progress'),
                                value: st.progress,
                                color: p.accent,
                                backgroundColor: p.content,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 36,
                          child: Text('${(st.progress * 100).round()}%',
                              textAlign: TextAlign.right, style: TextStyle(color: p.textMuted)),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                        _Flat(
                          key: const Key('export-cancel'),
                          label: run ? 'Cancelar' : 'Fechar',
                          enabled: true,
                          onTap: run ? n.cancel : close,
                        ),
                        const SizedBox(width: 6),
                        _Flat(
                          key: const Key('export-go'),
                          label: 'Exportar',
                          primary: true,
                          enabled: !busy,
                          onTap: n.start,
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.children);
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [
        SizedBox(width: 70, child: Text(label, style: TextStyle(color: p.textMuted))),
        Expanded(child: Wrap(spacing: 4, runSpacing: 4, children: children)),
      ]),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice(this.id, this.label, this.selected, this.enabled, this.onTap);
  final String id;
  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        key: Key(id),
        onTap: enabled ? onTap : null,
        child: Opacity(
          opacity: enabled ? 1 : .5,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: selected ? p.accent : p.content,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(label, style: TextStyle(fontSize: 11, color: selected ? Colors.white : p.text)),
          ),
        ),
      ),
    );
  }
}

class _Flat extends StatefulWidget {
  const _Flat({super.key, required this.label, required this.enabled, required this.onTap, this.primary = false});
  final String label;
  final bool enabled;
  final bool primary;
  final VoidCallback onTap;

  @override
  State<_Flat> createState() => _FlatState();
}

class _FlatState extends State<_Flat> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final bg = widget.primary ? p.accent : p.content;
    return MouseRegion(
      cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.enabled ? widget.onTap : null,
        child: Opacity(
          opacity: widget.enabled ? 1 : .5,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: _hover && widget.enabled ? Color.lerp(bg, Colors.white, .15) : bg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.gridLine),
            ),
            child: Text(widget.label,
                style: TextStyle(fontSize: 12, color: widget.primary ? Colors.white : p.text)),
          ),
        ),
      ),
    );
  }
}
