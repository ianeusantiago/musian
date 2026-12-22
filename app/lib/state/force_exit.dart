import 'dart:ffi';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Ends the process at once, whatever its threads are doing. A normal exit
/// waits for them, and the one that is stuck is the reason to be here.
final forceExitProvider = Provider<void Function()>((ref) => _terminate);

void _terminate() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final self = kernel.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>('GetCurrentProcess')();
  kernel.lookupFunction<Int32 Function(Pointer<Void>, Uint32), int Function(Pointer<Void>, int)>(
      'TerminateProcess')(self, 0);
}
