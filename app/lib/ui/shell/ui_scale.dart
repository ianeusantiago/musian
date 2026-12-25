import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/settings.dart';

/// Draws the whole app (menus and dialogs too) at the size the user chose:
/// it is laid out in a window that much smaller and magnified.
class UiScale extends ConsumerWidget {
  const UiScale({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final k = ref.watch(settingsProvider.select((s) => s.uiScale));
    final media = MediaQuery.of(context);
    final size = media.size / k;
    // The same widgets at 100 %, so changing it keeps everything as it is.
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: size,
        child: MediaQuery(
          data: media.copyWith(size: size, devicePixelRatio: media.devicePixelRatio * k),
          child: child,
        ),
      ),
    );
  }
}

/// [global] in the measures of the widgets, for distances between pointer
/// positions.
Offset scaledPoint(BuildContext context, Offset global) =>
    (Overlay.of(context).context.findRenderObject()! as RenderBox).globalToLocal(global);
