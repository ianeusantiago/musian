import 'package:flutter_test/flutter_test.dart';
import 'package:musian/engine/musian_ffi.dart';

void main() {
  test('windows uses the bundled dll', () {
    expect(musianLibraryName(isWindows: true), 'musian_engine.dll');
  });
  test('other platforms are unsupported', () {
    expect(() => musianLibraryName(isWindows: false), throwsUnsupportedError);
  });
}
