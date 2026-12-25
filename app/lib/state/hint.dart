import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/settings.dart';

/// Short status text shown in the toolbar's hint display (like FL's hint
/// bar) instead of mobile-style pop-up toasts. Clears itself after a while.
final hintProvider = NotifierProvider<HintNotifier, String?>(HintNotifier.new);

class HintNotifier extends Notifier<String?> {
  Timer? _timer;

  @override
  String? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void show(String message, {Duration duration = const Duration(seconds: 4)}) {
    _timer?.cancel();
    state = message;
    _timer = Timer(duration, () => state = null);
  }

  /// [show] for what the mouse is over: nothing when the user turned it off.
  void tip(String message) {
    if (ref.read(settingsProvider).hints) show(message);
  }

  void clear() {
    _timer?.cancel();
    state = null;
  }
}
