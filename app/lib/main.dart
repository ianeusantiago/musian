import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/project_state.dart';
import 'theme/musian_theme.dart';
import 'ui/home_screen.dart';
import 'ui/lifecycle_guard.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(
      [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  final container = ProviderContainer();
  try {
    await container.read(engineProvider).init();
  } catch (e) {
    // Library missing or musian_create failed: show why instead of a blank screen.
    runApp(EngineErrorApp(detail: '$e'));
    return;
  }
  runApp(UncontrolledProviderScope(container: container, child: const MusianApp()));
}

/// Shown when the native engine cannot start.
class EngineErrorApp extends StatelessWidget {
  const EngineErrorApp({super.key, required this.detail});
  final String detail;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Musian',
        debugShowCheckedModeBanner: false,
        theme: musianTheme(MusianThemeId.labWhite),
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.error_outline_rounded, size: 40, color: Nitrous.live),
                  const SizedBox(height: 16),
                  const Text('Não foi possível iniciar o motor de áudio',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w600, color: Nitrous.ink)),
                  const SizedBox(height: 8),
                  Text(detail,
                      textAlign: TextAlign.center,
                      style: Nitrous.mono.copyWith(fontSize: 12, color: Nitrous.inkMuted)),
                ]),
              ),
            ),
          ),
        ),
      );
}

class MusianApp extends StatelessWidget {
  const MusianApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Musian',
        debugShowCheckedModeBanner: false,
        theme: musianTheme(MusianThemeId.labWhite),
        home: const LifecycleGuard(child: HomeScreen()),
      );
}
