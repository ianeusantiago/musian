import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/project_state.dart';

/// Stops transport and closes the audio device while the app is in the
/// background; reopens the device (transport stopped) on resume.
///
/// Mobile only: on Windows `onHide` fires on minimize, and a DAW must keep
/// playing while minimized, so the guard does nothing there.
class LifecycleGuard extends ConsumerStatefulWidget {
  const LifecycleGuard({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<LifecycleGuard> createState() => _LifecycleGuardState();
}

class _LifecycleGuardState extends ConsumerState<LifecycleGuard> {
  late final AppLifecycleListener _listener;
  bool _suspended = false;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onHide: _pause,
      onPause: _pause,
      onResume: () {
        if (!_suspended) return;
        _suspended = false;
        ref.read(projectProvider.notifier).onResumed();
      },
    );
  }

  static bool get _desktop => defaultTargetPlatform == TargetPlatform.windows;

  void _pause() {
    if (_suspended || _desktop) return;
    _suspended = true;
    ref.read(projectProvider.notifier).onPaused();
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
