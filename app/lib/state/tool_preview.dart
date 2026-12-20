import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'notes.dart';

/// The notes an open Piano Roll tool dialog replaced with its live preview.
/// Saving writes [before] for that channel/pattern (a preview is never saved).
typedef ToolPreviewSession = ({int channel, int pattern, List<NoteModel> before});

class ToolPreview extends Notifier<ToolPreviewSession?> {
  @override
  ToolPreviewSession? build() => null;
  void begin(ToolPreviewSession s) => state = s;
  void end() => state = null;
}

final toolPreviewProvider = NotifierProvider<ToolPreview, ToolPreviewSession?>(ToolPreview.new);
