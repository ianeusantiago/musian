import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/musian_ffi.dart';

void main() {
  test('windows uses the DLL', () {
    expect(musianLibraryName(isWindows: true, isAndroid: false), 'musian_engine.dll');
  });
  test('android uses the .so', () {
    expect(musianLibraryName(isWindows: false, isAndroid: true), 'libmusian_engine.so');
  });
  test('other platforms are unsupported', () {
    expect(() => musianLibraryName(isWindows: false, isAndroid: false),
        throwsUnsupportedError);
  });
}
