import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/settings.dart';
import 'hint.dart';

/// Asks where to save; the path, or null if cancelled. Only asks: the chosen
/// file is never opened, created or emptied.
typedef SaveDialog = Future<String?> Function(
    {required String title, required String fileName, required String ext});

/// The Windows "Save as" dialog. `FilePicker.saveFile` must not be used for
/// this: it writes its `bytes` over the chosen file as soon as the user
/// accepts "replace?", so a later cancel or failure had already lost it.
/// Projects are offered the user's folder for them, if there is one.
final saveDialogProvider = Provider<SaveDialog>((ref) => ({required title, required fileName, required ext}) =>
    _saveDialog(title, fileName, ext,
        ext == 'musian' ? existingFolder(ref.read(settingsProvider).projectsFolder) : null));

/// [path] if it is a folder now, for a dialog to begin in.
String? existingFolder(String? path) => path != null && Directory(path).existsSync() ? path : null;

/// Off the UI isolate: the dialog blocks its thread until it closes.
Future<String?> _saveDialog(String title, String fileName, String ext, String? folder) =>
    Isolate.run(() => _showSaveDialog(title, safeFileName(fileName), ext, folder));

/// One save dialog at a time, for the project it was opened for. Also knows
/// which files the user asked for are still being written.
class SaveGate {
  SaveGate(this._ref);
  final Ref _ref;
  bool _open = false;
  final _writes = <Future<bool>>{};

  /// A save dialog is on screen.
  bool get open => _open;

  /// A file the user asked for is being written.
  bool get writing => _writes.isNotEmpty;

  /// Counts [write] (true when it went well) as work the app must not close on.
  Future<bool> track(Future<bool> write) async {
    final w = write.catchError((_) => false);
    _writes.add(w);
    try {
      return await write;
    } finally {
      _writes.remove(w);
    }
  }

  /// Waits for the writes in progress; false if one failed.
  Future<bool> settled() async => !(await Future.wait(_writes.toList())).contains(false);

  /// Runs [ask]; null when it is cancelled, when a dialog is already open or
  /// when [identity] (which project this is) changed meanwhile. The last two
  /// tell the user why.
  Future<String?> pick(Object Function() identity, Future<String?> Function() ask) async {
    final hint = _ref.read(hintProvider.notifier);
    if (_open) {
      hint.show('Já há uma janela de salvar aberta');
      return null;
    }
    final before = identity();
    _open = true;
    final String? path;
    try {
      path = await ask();
    } finally {
      _open = false;
    }
    if (path != null && identity() != before) {
      hint.show('Nada foi salvo: o projeto mudou enquanto a janela estava aberta');
      return null;
    }
    return path;
  }
}

final saveGateProvider = Provider<SaveGate>(SaveGate.new);

/// [picked] with `.ext` when it lacks it. Null when that names an existing
/// file, which the dialog did not ask about replacing.
String? withExtension(String picked, String ext) {
  if (picked.toLowerCase().endsWith('.$ext')) return picked;
  final path = '$picked.$ext';
  return File(path).existsSync() ? null : path;
}

/// Hint for a null [withExtension].
String fileExistsHint(String picked, String ext) =>
    'Já existe "${picked.split(RegExp(r'[\\/]')).last}.$ext": escolha outro nome';

/// [name] without the characters Windows refuses in file names.
String safeFileName(String name) => name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');

/// OPENFILENAMEW filter: display name, pattern, double NUL.
@visibleForTesting
String saveDialogFilter(String ext) => '*.$ext\x00*.$ext\x00\x00';

@visibleForTesting
int get openFileNameSize => sizeOf<_OpenFileName>();

final class _OpenFileName extends Struct {
  @Uint32()
  external int structSize;
  external Pointer<Void> owner;
  external Pointer<Void> instance;
  external Pointer<Uint16> filter;
  external Pointer<Uint16> customFilter;
  @Uint32()
  external int maxCustomFilter;
  @Uint32()
  external int filterIndex;
  external Pointer<Uint16> file;
  @Uint32()
  external int maxFile;
  external Pointer<Uint16> fileTitle;
  @Uint32()
  external int maxFileTitle;
  external Pointer<Uint16> initialDir;
  external Pointer<Uint16> title;
  @Uint32()
  external int flags;
  @Uint16()
  external int fileOffset;
  @Uint16()
  external int fileExtension;
  external Pointer<Uint16> defExt;
  @IntPtr()
  external int custData;
  external Pointer<Void> hook;
  external Pointer<Void> templateName;
  external Pointer<Void> reservedPtr;
  @Uint32()
  external int reserved;
  @Uint32()
  external int flagsEx;
}

const _overwritePrompt = 0x2, _hideReadOnly = 0x4, _noChangeDir = 0x8, _pathMustExist = 0x800;
const _noTestFileCreate = 0x10000, _explorer = 0x80000;
const _maxPath = 32768;

/// The app's main window (runner class name, this process), or null.
Pointer<Void> _mainWindow() {
  final user = DynamicLibrary.open('user32.dll');
  final findWindow = user.lookupFunction<
      Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Utf16>, Pointer<Utf16>),
      Pointer<Void> Function(
          Pointer<Void>, Pointer<Void>, Pointer<Utf16>, Pointer<Utf16>)>('FindWindowExW');
  final processOf = user.lookupFunction<Uint32 Function(Pointer<Void>, Pointer<Uint32>),
      int Function(Pointer<Void>, Pointer<Uint32>)>('GetWindowThreadProcessId');
  return using((arena) {
    final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16(allocator: arena);
    final owner = arena<Uint32>();
    var w = findWindow(nullptr, nullptr, cls, nullptr);
    while (w != nullptr) {
      processOf(w, owner);
      if (owner.value == pid) return w;
      w = findWindow(nullptr, w, cls, nullptr);
    }
    return nullptr;
  });
}

String? _showSaveDialog(String title, String fileName, String ext, String? folder) {
  final ole = DynamicLibrary.open('ole32.dll');
  final coInit = ole.lookupFunction<Int32 Function(Pointer<Void>, Uint32), int Function(Pointer<Void>, int)>(
      'CoInitializeEx');
  final coUninit = ole.lookupFunction<Void Function(), void Function()>('CoUninitialize');
  final dlg = DynamicLibrary.open('comdlg32.dll');
  final getSave = dlg.lookupFunction<Int32 Function(Pointer<_OpenFileName>), int Function(Pointer<_OpenFileName>)>(
      'GetSaveFileNameW');
  final lastError = dlg.lookupFunction<Uint32 Function(), int Function()>('CommDlgExtendedError');

  final com = coInit(nullptr, 0x2 | 0x4); // apartment threaded, no OLE1 DDE
  try {
    return using((arena) {
      Pointer<Uint16> str(String s) => s.toNativeUtf16(allocator: arena).cast();
      final file = arena<Uint16>(_maxPath);
      final units = fileName.codeUnits;
      final n = units.length < _maxPath ? units.length : _maxPath - 1;
      for (var i = 0; i < n; i++) {
        file[i] = units[i];
      }
      file[n] = 0;
      // Arena memory is zeroed: every other field stays null / 0.
      final o = arena<_OpenFileName>();
      o.ref
        ..structSize = sizeOf<_OpenFileName>()
        ..owner = _mainWindow() // modal: the project cannot be swapped behind it
        ..filter = str(saveDialogFilter(ext))
        ..filterIndex = 1
        ..file = file
        ..maxFile = _maxPath
        ..title = str(title)
        ..initialDir = folder == null ? nullptr : str(folder)
        // No defExt: Windows appends only its first 3 characters ("teste.mus").
        // [withExtension] adds the whole extension and checks for a clash.
        ..flags = _overwritePrompt | _hideReadOnly | _noChangeDir | _pathMustExist | _noTestFileCreate | _explorer;
      if (getSave(o) != 0) return file.cast<Utf16>().toDartString();
      final error = lastError();
      if (error != 0) throw StateError('GetSaveFileNameW failed (0x${error.toRadixString(16)})');
      return null; // cancelled
    });
  } finally {
    if (com >= 0) coUninit();
  }
}
