import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../chrome/pcb_painter.dart';

import '../../engine/engine_api.dart';
import '../../state/channel_rack.dart';
import '../../state/hint.dart';
import '../../state/project_state.dart';
import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart';

const double kBrowserWidth = 210;
const _audioExt = {'.wav', '.flac', '.mp3'};

typedef FolderPicker = Future<String?> Function();

final folderPickerProvider = Provider<FolderPicker>(
  (ref) =>
      () async => (await FilePicker.pickDirectory(
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      ))?.toFilePath(windows: true),
);

/// Packs root chosen by the user; kept in memory only for now.
class PacksFolder extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? path) => state = path;
}

final packsFolderProvider = NotifierProvider<PacksFolder, String?>(
  PacksFolder.new,
);

/// Left browser (mockup v4 `.browser`): current project and a Packs tree.
class BrowserPanel extends ConsumerWidget {
  const BrowserPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tracks = ref.watch(projectProvider.select((s) => s.tracks));
    final root = ref.watch(packsFolderProvider);
    final head = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: dark ? p.phosphor : const Color(0xFF5A2D82),
    );
    return Container(
      width: kBrowserWidth,
      decoration: BoxDecoration(
        color: p.base,
        border: Border(
          right: BorderSide(color: dark ? p.panel : const Color(0xFFE2E0E8)),
        ),
      ),
      child: Stack(
        children: [
          // Circuit board lives only in the sidebar (both themes).
          const Positioned.fill(child: PcbBackground()),
          Positioned.fill(
            child: ColoredBox(
              color: dark
                  ? const Color(0xB31E1E25)
                  : Colors.white.withValues(alpha: .65),
            ),
          ),
          DefaultTextStyle(
            style: TextStyle(fontSize: 12, color: p.text),
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              children: [
                _Row(text: '▾ Projeto atual', style: head),
                const _Row(text: '   Patterns'),
                const _Row(text: '   Samples'),
                for (final t in tracks) _Row(text: '      ${t.name}'),
                const _Row(text: '▸ Plugins'),
                const _Row(text: '▸ Presets'),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: _Row(text: '▾ Packs', style: head),
                    ),
                    IconButton(
                      key: const Key('choosePacks'),
                      tooltip: 'Escolher pasta…',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      color: head.color,
                      icon: const Icon(Icons.folder_open_rounded),
                      onPressed: () async {
                        final dir = await ref.read(folderPickerProvider)();
                        if (dir != null) {
                          ref.read(packsFolderProvider.notifier).set(dir);
                        }
                      },
                    ),
                  ],
                ),
                if (root == null)
                  _Row(
                    text: '   Escolher pasta…',
                    muted: true,
                    onTap: () async {
                      final dir = await ref.read(folderPickerProvider)();
                      if (dir != null) {
                        ref.read(packsFolderProvider.notifier).set(dir);
                      }
                    },
                  )
                else
                  _DirChildren(key: ValueKey(root), path: root, depth: 0),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DirChildren extends StatelessWidget {
  const _DirChildren({super.key, required this.path, required this.depth});
  final String path;
  final int depth;

  @override
  Widget build(BuildContext context) {
    List<FileSystemEntity> items;
    try {
      items =
          Directory(path).listSync(followLinks: false).where((e) {
            if (e is Directory) return true;
            final n = e.path.toLowerCase();
            return e is File && _audioExt.any(n.endsWith);
          }).toList()..sort((a, b) {
            final da = a is Directory ? 0 : 1, db = b is Directory ? 0 : 1;
            return da != db
                ? da - db
                : _name(a.path)
                      .toLowerCase()
                      .compareTo(_name(b.path).toLowerCase());
          });
    } on FileSystemException {
      items = const [];
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in items)
          e is Directory
              ? _DirNode(key: ValueKey(e.path), path: e.path, depth: depth)
              : _FileNode(key: ValueKey(e.path), path: e.path, depth: depth),
      ],
    );
  }
}

String _name(String path) => path.split(RegExp(r'[\\/]')).last;

class _DirNode extends StatefulWidget {
  const _DirNode({super.key, required this.path, required this.depth});
  final String path;
  final int depth;

  @override
  State<_DirNode> createState() => _DirNodeState();
}

class _DirNodeState extends State<_DirNode> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Row(
        text:
            '${'   ' * widget.depth}${_open ? '▾' : '▸'} ${_name(widget.path)}',
        onTap: () => setState(() => _open = !_open),
      ),
      if (_open) _DirChildren(path: widget.path, depth: widget.depth + 1),
    ],
  );
}

class _FileNode extends ConsumerWidget {
  const _FileNode({super.key, required this.path, required this.depth});
  final String path;
  final int depth;

  Future<void> _guard(BuildContext context, WidgetRef ref, Future<void> Function() f) async {
    try {
      await f();
    } on MusianLoadException {
      if (!context.mounted) return;
      ref.read(hintProvider.notifier).show('Não foi possível abrir este arquivo');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final row = _Row(
      text: '${'   ' * depth}  ${_name(path)}',
      // Click: new playlist lane (at once, no double-click wait).
      // Right-click or drag onto the rack: new Channel Rack channel.
      hint: 'Clique: nova faixa  |  Botão direito ou arrastar: Channel Rack',
      onTap: () => _guard(context, ref, () => ref.read(projectProvider.notifier).addFile(path)),
      onSecondaryTap: () => _guard(context, ref, () async {
        ref.read(windowManagerProvider.notifier).open(WindowKind.channelRack);
        await ref.read(channelRackProvider.notifier).add(path);
      }),
    );
    // Drag onto the Channel Rack to add a channel.
    return Draggable<String>(
      data: path,
      feedback: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: p.panel,
          border: Border.all(color: p.accent),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(_name(path),
            style: TextStyle(fontSize: 11, color: p.text, decoration: TextDecoration.none)),
      ),
      child: row,
    );
  }
}

class _Row extends ConsumerStatefulWidget {
  const _Row(
      {required this.text, this.style, this.onTap, this.onSecondaryTap, this.hint, this.muted = false});
  final String text;
  final TextStyle? style;
  final VoidCallback? onTap;
  final VoidCallback? onSecondaryTap;
  final String? hint;
  final bool muted;

  @override
  ConsumerState<_Row> createState() => _RowState();
}

class _RowState extends ConsumerState<_Row> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sel = _hover && widget.onTap != null;
    return MouseRegion(
      onEnter: (_) {
        setState(() => _hover = true);
        if (widget.hint != null) ref.read(hintProvider.notifier).show(widget.hint!);
      },
      onExit: (_) {
        setState(() => _hover = false);
        if (widget.hint != null) ref.read(hintProvider.notifier).clear();
      },
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      child: GestureDetector(
        onTap: widget.onTap,
        onSecondaryTap: widget.onSecondaryTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5),
            color: sel ? p.accent.withValues(alpha: dark ? .35 : .14) : null,
          ),
          child: Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (widget.style ?? const TextStyle()).copyWith(
              color:
                  widget.style?.color ??
                  (sel
                      ? (dark ? Colors.white : const Color(0xFF5A2D82))
                      : null) ??
                  (widget.muted ? p.textMuted : null),
            ),
          ),
        ),
      ),
    );
  }
}
