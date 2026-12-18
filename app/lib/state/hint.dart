import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  void clear() {
    _timer?.cancel();
    state = null;
  }
}
