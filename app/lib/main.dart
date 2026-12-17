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
  await container.read(engineProvider).init();
  runApp(UncontrolledProviderScope(container: container, child: const MusianApp()));
}

class MusianApp extends StatelessWidget {
  const MusianApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Musian',
        debugShowCheckedModeBanner: false,
        theme: musianTheme(),
        home: const LifecycleGuard(child: HomeScreen()),
      );
}
