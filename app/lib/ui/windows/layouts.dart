import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_settings.dart';
import 'window_manager.dart';

const _kSection = 'windows', _kLayout = 'layout';

/// Ready layouts: windows and their places as parts of the workspace.
const kLayouts = <String, Map<WindowKind, Rect>>{
  'Composição': {
    WindowKind.channelRack: Rect.fromLTWH(0, 0, .6, .36),
    WindowKind.pianoRoll: Rect.fromLTWH(0, .37, 1, .63),
  },
  'Mixagem': {WindowKind.mixer: Rect.fromLTWH(0, .35, 1, .65)},
};

/// The windows a layout holds: those that show the project, not one channel or
/// effect of it.
const _kept = {WindowKind.channelRack, WindowKind.pianoRoll, WindowKind.mixer};

void showLayout(WindowManager wm, Map<WindowKind, Rect> parts) {
  final s = wm.workspace;
  wm.show({
    for (final MapEntry(key: k, value: r) in parts.entries)
      k: Rect.fromLTRB(r.left * s.width, r.top * s.height, r.right * s.width, r.bottom * s.height),
  });
}

/// "Meu layout", or null when none (or a damaged one) is kept.
Map<WindowKind, Rect>? readLayout(Object? saved) {
  if (saved is! List) return null;
  final kinds = {for (final k in _kept) k.name: k};
  final out = <WindowKind, Rect>{};
  for (final x in saved) {
    if (x case {'kind': final String kind, 'rect': [final num l, final num t, final num w, final num h]}
        when kinds[kind] != null && [l, t, w, h].every((v) => v.isFinite)) {
      out[kinds[kind]!] = Rect.fromLTWH(l.toDouble(), t.toDouble(), w.toDouble(), h.toDouble());
    }
  }
  return out.isEmpty ? null : out;
}

final myLayoutProvider = Provider<Map<WindowKind, Rect>?>(
    (ref) => readLayout(ref.watch(appSettingsProvider.select((s) => s.get<List<Object?>>(_kSection, _kLayout, const [])))));

List<WindowState> _layoutWindows(List<WindowState> all) =>
    [for (final w in all) if (_kept.contains(w.kind) && !w.minimized) w];

/// Whether there is something for "Guardar como meu layout".
bool canKeepLayout(List<WindowState> windows) => _layoutWindows(windows).isNotEmpty;

void keepLayout(WidgetRef ref) => ref.read(appSettingsProvider.notifier).set(_kSection, _kLayout, [
      for (final w in _layoutWindows(ref.read(windowManagerProvider)))
        {
          'kind': w.kind.name,
          'rect': [w.rect.left, w.rect.top, w.rect.width, w.rect.height],
        },
    ]);
