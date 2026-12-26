import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/audio_output.dart';
import 'state/autosave.dart';
import 'state/midi_input.dart';
import 'state/startup.dart';
import 'state/templates.dart';
import 'theme/musian_theme.dart';
import 'theme/settings.dart';
import 'ui/shell/desktop_shell.dart';
import 'ui/shell/ui_scale.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final empty = shiftHeld();
  final container = ProviderContainer();
  await loadSettings(container);
  try {
    await startEngine(container);
  } catch (e) {
    // Library missing or musian_create failed: show why instead of a blank screen.
    runApp(EngineErrorApp(detail: '$e'));
    return;
  }
  runApp(UncontrolledProviderScope(container: container, child: const MusianApp()));
  container.read(audioOutputProvider.notifier).start();
  container.read(midiInputsProvider.notifier).start();
  await Future.wait([
    container.read(autosaveProvider.notifier).start(),
    container.read(templatesProvider.notifier).refresh(),
  ]);
  await openStartProject(container, empty: empty || shiftHeld());
}

/// Shown when the native engine cannot start.
class EngineErrorApp extends StatelessWidget {
  const EngineErrorApp({super.key, required this.detail});
  final String detail;

  @override
  Widget build(BuildContext context) {
    final p = MusianPalette.labWhite;
    return MaterialApp(
        title: 'Musian',
        debugShowCheckedModeBanner: false,
        theme: musianTheme(MusianThemeId.labWhite),
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.error_outline_rounded, size: 40, color: p.record),
                  const SizedBox(height: 16),
                  Text('Não foi possível iniciar o motor de áudio',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w600, color: p.text)),
                  const SizedBox(height: 8),
                  Text(detail,
                      textAlign: TextAlign.center,
                      style: musianMono.copyWith(fontSize: 12, color: p.textMuted)),
                ]),
              ),
            ),
          ),
        ),
      );
  }
}

class MusianApp extends ConsumerWidget {
  const MusianApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
        title: 'Musian',
        debugShowCheckedModeBanner: false,
        theme: musianTheme(ref.watch(settingsProvider.select((s) => s.themeId))),
        builder: (_, child) => UiScale(child: child!),
        home: const DesktopShell(),
      );
}
