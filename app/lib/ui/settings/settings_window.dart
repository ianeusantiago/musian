import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/musian_theme.dart';
import '../windows/window_manager.dart';
import 'audio_tab.dart';
import 'controls.dart';
import 'files_tab.dart';
import 'general_tab.dart';
import 'midi_tab.dart';
import 'project_tab.dart';

/// One tab of Configurações.
typedef SettingsTab = ({String id, String label, Widget child});

/// The tabs, in order. A new one is a line here.
const settingsTabs = <SettingsTab>[
  (id: 'audio', label: 'Áudio', child: AudioTab()),
  (id: 'midi', label: 'MIDI', child: MidiTab()),
  (id: 'general', label: 'Geral', child: GeneralTab()),
  (id: 'files', label: 'Arquivos', child: FilesTab()),
  (id: 'project', label: 'Projeto', child: ProjectTab()),
];

/// Id of the tab shown; the window comes back to it.
class SettingsTabNotifier extends Notifier<String> {
  @override
  String build() => settingsTabs.first.id;
  void show(String id) => state = id;
}

final settingsTabProvider = NotifierProvider<SettingsTabNotifier, String>(SettingsTabNotifier.new);

/// Shows Configurações, on top, at [tab] (default: the last one).
void openSettings(WindowManager windows, SettingsTabNotifier tabs, [String? tab]) {
  if (tab != null) tabs.show(tab);
  windows.open(WindowKind.settings);
}

/// F11: the tab [id], or closes the window when that is what shows.
void toggleSettings(WidgetRef ref, String id) {
  final wins = ref.read(windowManagerProvider);
  final showing = wins.isNotEmpty && wins.last.kind == WindowKind.settings && !wins.last.minimized;
  final windows = ref.read(windowManagerProvider.notifier);
  if (showing && ref.read(settingsTabProvider) == id) {
    windows.close(WindowKind.settings);
  } else {
    openSettings(windows, ref.read(settingsTabProvider.notifier), id);
  }
}

class SettingsWindowBody extends ConsumerStatefulWidget {
  const SettingsWindowBody({super.key});

  @override
  ConsumerState<SettingsWindowBody> createState() => _SettingsWindowBodyState();
}

class _SettingsWindowBodyState extends ConsumerState<SettingsWindowBody> {
  final _focus = FocusNode(debugLabel: 'settings', skipTraversal: true);

  @override
  void initState() {
    super.initState();
    _takeFocus();
  }

  void _takeFocus() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_focus.hasFocus) _focus.requestFocus();
      });

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _step(int by) {
    final i = settingsTabs.indexWhere((t) => t.id == ref.read(settingsTabProvider));
    ref.read(settingsTabProvider.notifier).show(settingsTabs[(i + by) % settingsTabs.length].id);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).extension<MusianPalette>()!;
    // Gone, it must not keep the keyboard from the shell's shortcuts.
    ref.listen(windowManagerProvider.select((l) => l.any((w) => w.kind == WindowKind.settings && !w.minimized)),
        (_, shown) {
      if (shown) {
        _takeFocus();
      } else if (_focus.hasFocus) {
        FocusManager.instance.primaryFocus?.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
        if (_focus.hasFocus) _focus.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
      }
    });
    final id = ref.watch(settingsTabProvider);
    final tab = settingsTabs.firstWhere((t) => t.id == id, orElse: () => settingsTabs.first);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            ref.read(windowManagerProvider.notifier).close(WindowKind.settings),
        const SingleActivator(LogicalKeyboardKey.tab, control: true): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => _step(-1),
      },
      child: Focus(
        focusNode: _focus,
        child: FocusTraversalGroup(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              width: 116,
              color: p.panel,
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final t in settingsTabs)
                    SettingFocus(
                      key: Key('set-tab-${t.id}'),
                      onPress: () => ref.read(settingsTabProvider.notifier).show(t.id),
                      builder: (_, hover, _) => Container(
                        margin: const EdgeInsets.only(bottom: 2),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: t.id == tab.id ? p.accent : p.accent.withValues(alpha: hover ? .12 : 0),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(t.label,
                            style: TextStyle(fontSize: 12, color: t.id == tab.id ? Colors.white : p.text)),
                      ),
                    ),
                ]),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                key: PageStorageKey('settings-${tab.id}'),
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                child: KeyedSubtree(key: ValueKey(tab.id), child: tab.child),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
