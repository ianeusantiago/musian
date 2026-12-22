import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/engine_api.dart';
import '../project/musian_file.dart';
import '../ui/windows/window_manager.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'history.dart';
import 'project_file.dart';
import 'project_state.dart';

const kEditOpenFailedHint = 'Não foi possível abrir o áudio';
const kEditTooLongHint = 'Arquivo longo demais para o editor';
const kEditNoMemoryHint = 'Sem memória para editar';
const kEditSaveFailedHint = 'Não foi possível salvar a edição';
const kEditLoadFailedHint = 'Não foi possível carregar a edição';
const kEditBusyHint = 'Aplique ou descarte as alterações do editor de áudio primeiro';
const kRepointFailedHint = 'Não foi possível trocar o áudio';
const kEditsFolderName = 'Edições';
const kGainMinDb = -24.0, kGainMaxDb = 24.0;

/// Smallest visible span (frames) when zoomed in.
const kMinViewFrames = 32;

/// What the editor edits: an audio clip or a sampler channel (ids as they were
/// when opened; resolved through the clip/channel aliases).
typedef AudioEditTarget = ({int? clip, int? channel});

typedef FrameRange = ({int start, int end});

class AudioEditorModel {
  const AudioEditorModel({
    required this.target,
    required this.path,
    required this.handle,
    required this.length,
    this.rate = 48000,
    this.channels = 2,
    this.selection,
    this.cursor = 0,
    this.viewStart = 0,
    required this.viewFrames,
    this.loop = false,
    this.gainDb = 0,
    this.depth = 0,
    this.canUndo = false,
    this.canRedo = false,
    this.previewing = false,
    this.previewPos = -1,
    this.revision = 0,
    this.prompting = false,
    this.busy = false,
  });

  final AudioEditTarget target;

  /// Source file (never modified).
  final String path;
  final int handle, length, rate, channels;
  final FrameRange? selection;
  final int cursor;
  final int viewStart, viewFrames;
  final bool loop;
  final double gainDb;

  /// Edits applied since open (undo lowers it): unapplied changes when != 0.
  final int depth;
  bool get dirty => depth != 0;
  final bool canUndo, canRedo;
  final bool previewing;
  final int previewPos;

  /// Bumped when the samples change (peaks must be re-read).
  final int revision;

  /// The "Aplicar alterações?" panel is showing.
  final bool prompting;
  final bool busy;

  String get name => baseNameOf(path);

  /// Range an op works on: the selection, or the whole file.
  FrameRange get opRange => selection ?? (start: 0, end: length);

  AudioEditorModel copyWith({
    int? length,
    FrameRange? Function()? selection,
    int? cursor,
    int? viewStart,
    int? viewFrames,
    bool? loop,
    double? gainDb,
    int? depth,
    bool? canUndo,
    bool? canRedo,
    bool? previewing,
    int? previewPos,
    int? revision,
    bool? prompting,
    bool? busy,
  }) =>
      AudioEditorModel(
        target: target,
        path: path,
        handle: handle,
        rate: rate,
        channels: channels,
        length: length ?? this.length,
        selection: selection == null ? this.selection : selection(),
        cursor: cursor ?? this.cursor,
        viewStart: viewStart ?? this.viewStart,
        viewFrames: viewFrames ?? this.viewFrames,
        loop: loop ?? this.loop,
        gainDb: gainDb ?? this.gainDb,
        depth: depth ?? this.depth,
        canUndo: canUndo ?? this.canUndo,
        canRedo: canRedo ?? this.canRedo,
        previewing: previewing ?? this.previewing,
        previewPos: previewPos ?? this.previewPos,
        revision: revision ?? this.revision,
        prompting: prompting ?? this.prompting,
        busy: busy ?? this.busy,
      );
}

String baseNameOf(String path) {
  final file = path.split(RegExp(r'[\\/]')).last;
  final dot = file.lastIndexOf('.');
  return dot > 0 ? file.substring(0, dot) : file;
}

/// `<project folder>/Edições` for a saved project, else `<documents>/Musian/Edições`.
String editsFolderFor(String? projectPath, String documents) {
  final sep = Platform.pathSeparator;
  if (projectPath != null) {
    final i = projectPath.lastIndexOf(RegExp(r'[\\/]'));
    if (i > 0) return '${projectPath.substring(0, i)}$sep$kEditsFolderName';
  }
  return '$documents${sep}Musian$sep$kEditsFolderName';
}

/// First `<nome>_ed<n>.wav` in [folder] that does not exist (n from 1); a
/// trailing `_ed<n>` of the source name is dropped so re-edits count on.
String nextEditPath(String folder, String source) {
  final base = baseNameOf(sampleFileName(source)).replaceFirst(RegExp(r'_ed\d+$'), '');
  final sep = Platform.pathSeparator;
  for (var n = 1;; n++) {
    final p = '$folder$sep${base}_ed$n.wav';
    if (!File(p).existsSync() && !Directory(p).existsSync()) return p;
  }
}

/// Documents folder (tests override).
final documentsRootProvider = Provider<Future<String> Function()>(
    (ref) => () async => (await getApplicationDocumentsDirectory()).path);

/// The audio editor (one at a time, [WindowKind.audioEditor]). Holds an engine
/// edit handle while open; [closeNow] frees it.
class AudioEditor extends Notifier<AudioEditorModel?> {
  EngineApi get _engine => ref.read(engineProvider);
  HintNotifier get _hint => ref.read(hintProvider.notifier);
  WindowManager get _wm => ref.read(windowManagerProvider.notifier);

  /// Bumped by close/reset/dispose: in-flight opens and applies check it.
  int _gen = 0;
  Timer? _poll;

  /// Engine handle held now (freed on dispose without reading [state]).
  int? _handle;

  @override
  AudioEditorModel? build() {
    _wm.closeGuards[WindowKind.audioEditor] = requestClose;
    final engine = ref.read(engineProvider);
    ref.onDispose(() {
      _gen++;
      _poll?.cancel();
      final h = _handle;
      _handle = null;
      if (h != null) {
        try {
          engine.editPreviewStop();
          engine.editClose(h);
        } catch (_) {}
      }
    });
    return null;
  }

  /// Opens the editor on audio clip [clipId]'s file.
  Future<bool> openClip(int clipId) async {
    final ps = ref.read(projectProvider.notifier);
    final c = ps.clipById(ps.resolve(clipId));
    if (c == null || c.isPattern || c.isAutomation || c.path.isEmpty) return false;
    if (_lockedHint(clipId)) return false;
    return _open((clip: clipId, channel: null), c.path);
  }

  /// Opens the editor on sampler channel [channelId]'s sample.
  Future<bool> openChannel(int channelId) async {
    final rack = ref.read(channelRackProvider.notifier);
    final c = rack.byId(rack.resolve(channelId));
    if (c == null || c.isSynth || c.path.isEmpty) return false;
    return _open((clip: null, channel: channelId), c.path);
  }

  Future<bool> _open(AudioEditTarget target, String path) async {
    final cur = state;
    if (cur != null) {
      if (cur.target == target) {
        _wm.open(WindowKind.audioEditor);
        return true;
      }
      if (cur.dirty) {
        _wm.open(WindowKind.audioEditor);
        _hint.show(kEditBusyHint);
        return false;
      }
      closeNow();
    }
    final gen = ++_gen;
    final h = await _engine.editOpen(path);
    if (gen != _gen) {
      if (h > 0) _engine.editClose(h);
      return false;
    }
    if (h <= 0) {
      _hint.show(h == -2 ? kEditTooLongHint : kEditOpenFailedHint);
      return false;
    }
    _handle = h;
    final len = _engine.editLength(h);
    final info = _engine.editInfo(h);
    state = AudioEditorModel(
      target: target,
      path: path,
      handle: h,
      length: len,
      rate: info?.rate ?? 48000,
      channels: info?.channels ?? 2,
      viewFrames: math.max(1, len),
    );
    _wm.open(WindowKind.audioEditor);
    return true;
  }

  // ---- selection / cursor ----

  int _clampFrame(int f) => f.clamp(0, state?.length ?? 0);

  FrameRange? _range(int a, int b) {
    final x = _clampFrame(math.min(a, b)), y = _clampFrame(math.max(a, b));
    return x < y ? (start: x, end: y) : null;
  }

  void select(int a, int b) {
    final m = state;
    if (m == null) return;
    state = m.copyWith(selection: () => _range(a, b), cursor: _clampFrame(math.min(a, b)));
  }

  void clearSelection() {
    final m = state;
    if (m != null) state = m.copyWith(selection: () => null);
  }

  void selectAll() {
    final m = state;
    if (m != null && m.length > 0) state = m.copyWith(selection: () => (start: 0, end: m.length));
  }

  int? _anchor;

  /// Mouse down at [frame]; [extend] (Shift) keeps the far end of the
  /// current selection as the anchor.
  void beginSelect(int frame, {bool extend = false}) {
    final m = state;
    if (m == null) return;
    final f = _clampFrame(frame);
    final s = m.selection;
    if (extend && s != null) {
      _anchor = (f - s.start).abs() > (f - s.end).abs() ? s.start : s.end;
      state = m.copyWith(selection: () => _range(_anchor!, f));
      return;
    }
    if (extend) {
      _anchor = m.cursor;
      state = m.copyWith(selection: () => _range(_anchor!, f));
      return;
    }
    _anchor = f;
    state = m.copyWith(selection: () => null, cursor: f);
  }

  void dragSelect(int frame) {
    final m = state, a = _anchor;
    if (m == null || a == null) return;
    final r = _range(a, frame);
    state = m.copyWith(selection: () => r, cursor: r?.start ?? _clampFrame(a));
  }

  void endSelect() => _anchor = null;

  void setLoop(bool on) {
    final m = state;
    if (m != null) state = m.copyWith(loop: on);
  }

  void setGainDb(double db) {
    final m = state;
    if (m == null || !db.isFinite) return;
    state = m.copyWith(gainDb: db.clamp(kGainMinDb, kGainMaxDb).toDouble());
  }

  // ---- view (zoom / scroll) ----

  int get _minView => math.min(kMinViewFrames, math.max(1, state?.length ?? 1));

  /// Frame under x in a waveform [width] px wide.
  int frameAt(double x, double width) {
    final m = state;
    if (m == null || width <= 0) return 0;
    return _clampFrame((m.viewStart + x / width * m.viewFrames).round());
  }

  /// Zooms by [factor] (> 1 = in) keeping the frame under [anchor] (0..1 of
  /// the view width) in place.
  void zoomAt(double factor, double anchor) {
    final m = state;
    if (m == null || !(factor > 0)) return;
    final a = anchor.clamp(0.0, 1.0);
    final len = math.max(1, m.length);
    final nv = (m.viewFrames / factor).round().clamp(_minView, len);
    final at = m.viewStart + a * m.viewFrames;
    final ns = (at - a * nv).round().clamp(0, len - nv);
    state = m.copyWith(viewStart: ns, viewFrames: nv);
  }

  void scrollBy(int frames) {
    final m = state;
    if (m == null) return;
    final len = math.max(1, m.length);
    state = m.copyWith(viewStart: (m.viewStart + frames).clamp(0, len - m.viewFrames));
  }

  /// Peaks of the visible span, see [EngineApi.editPeaks].
  Float32List peaks(int bins) {
    final m = state;
    if (m == null || bins <= 0 || m.length <= 0) return Float32List(0);
    final to = math.min(m.length, m.viewStart + m.viewFrames);
    return _engine.editPeaks(m.handle, m.viewStart, to, bins);
  }

  // ---- ops ----

  /// Cortar/Apagar/Silenciar need a selection (Apagar: not the whole file).
  bool canApply(int op) {
    final m = state;
    if (m == null || m.busy || m.prompting || m.length <= 0) return false;
    final s = m.selection;
    return switch (op) {
      EditOp.crop || EditOp.silence => s != null,
      EditOp.delete => s != null && s.end - s.start < m.length,
      _ => true,
    };
  }

  bool apply(int op) {
    final m = state;
    if (m == null || !canApply(op)) return false;
    _stopPreview();
    final r = m.opRange;
    final res = _engine.editApply(
        m.handle, op, r.start, r.end, op == EditOp.gain ? m.gainDb : 0);
    if (res == -4) _hint.show(kEditNoMemoryHint);
    if (res != 0) return false;
    final cur = state!;
    final len = _engine.editLength(m.handle);
    FrameRange? sel = cur.selection;
    var cursor = cur.cursor;
    if (op == EditOp.delete) {
      sel = null;
      cursor = r.start;
    } else if (op == EditOp.crop) {
      sel = null;
      cursor = 0;
    }
    _setAfterEdit(cur, len, sel, cursor, cur.depth + 1);
    return true;
  }

  void _setAfterEdit(AudioEditorModel m, int len, FrameRange? sel, int cursor, int depth) {
    final l = math.max(1, len);
    if (sel != null && sel.end > len) sel = sel.start < len ? (start: sel.start, end: len) : null;
    final int vf = m.viewFrames >= m.length ? l : m.viewFrames.clamp(math.min(kMinViewFrames, l), l);
    state = m.copyWith(
      length: len,
      selection: () => sel,
      cursor: cursor.clamp(0, len),
      viewFrames: vf,
      viewStart: m.viewStart.clamp(0, l - vf),
      depth: depth,
      canUndo: _engine.editCanUndo(m.handle),
      canRedo: _engine.editCanRedo(m.handle),
      revision: m.revision + 1,
    );
  }

  bool undo() => _step(true);
  bool redo() => _step(false);

  bool _step(bool undo) {
    final m = state;
    if (m == null || m.busy || m.prompting) return false;
    _stopPreview();
    final res = undo ? _engine.editUndo(m.handle) : _engine.editRedo(m.handle);
    if (res == -4) _hint.show(kEditNoMemoryHint);
    if (res != 0) return false;
    final cur = state!;
    _setAfterEdit(cur, _engine.editLength(m.handle), cur.selection, cur.cursor,
        cur.depth + (undo ? -1 : 1));
    return true;
  }

  // ---- preview ----

  /// Espaço: plays from the cursor to the end, or the selection (looping
  /// when Loop is on); again stops.
  void togglePreview() {
    final m = state;
    if (m == null) return;
    if (m.previewing) {
      _stopPreview();
      return;
    }
    final s = m.selection;
    var from = s?.start ?? m.cursor;
    final to = s?.end ?? m.length;
    if (from >= to) from = 0;
    if (from >= to) return;
    final ps = ref.read(projectProvider.notifier);
    if (ref.read(projectProvider).isPlaying) ps.pause();
    final res = _engine.editPreview(m.handle, from, to, s != null && m.loop);
    if (res == -4) _hint.show(kEditNoMemoryHint);
    if (res != 0) return;
    state = m.copyWith(previewing: true, previewPos: from);
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 33), (_) => pollPreview());
  }

  /// Reads the preview position; ends the preview state when it stopped.
  void pollPreview() {
    final m = state;
    if (m == null || !m.previewing) {
      _poll?.cancel();
      return;
    }
    final p = _engine.editPreviewPos();
    if (p < 0) {
      _poll?.cancel();
      state = m.copyWith(previewing: false, previewPos: -1);
    } else if (p != m.previewPos) {
      state = m.copyWith(previewPos: p);
    }
  }

  void _stopPreview() {
    _poll?.cancel();
    final m = state;
    if (m == null || !m.previewing) return;
    _engine.editPreviewStop();
    state = m.copyWith(previewing: false, previewPos: -1);
  }

  // ---- close / apply ----

  /// Close button: with unapplied changes shows "Aplicar alterações?" and
  /// returns false; otherwise closes.
  bool requestClose() {
    final m = state;
    if (m == null) return true;
    if (m.busy) return false;
    if (m.dirty) {
      state = m.copyWith(prompting: true);
      _wm.open(WindowKind.audioEditor);
      return false;
    }
    closeNow();
    return true;
  }

  void cancelPrompt() {
    final m = state;
    if (m != null) state = m.copyWith(prompting: false);
  }

  /// Descartar (or New/Open/reset): closes without applying, frees the handle.
  void closeNow() {
    _gen++;
    _anchor = null;
    _stopPreview();
    final m = state;
    _handle = null;
    if (m != null) {
      _engine.editClose(m.handle);
      state = null;
    }
    _wm.close(WindowKind.audioEditor);
  }

  /// Aplicar: saves `<nome>_ed<n>.wav` in the Edições folder, points the
  /// target at it (one project undo step) and closes. False on failure (the
  /// editor stays open).
  Future<bool> applyChanges() async {
    final m = state;
    if (m == null || m.busy) return false;
    if (!m.dirty) {
      closeNow();
      return true;
    }
    if (m.target.clip case final id? when _lockedHint(id)) return false;
    _stopPreview();
    final gen = _gen;
    state = state!.copyWith(busy: true, prompting: false);
    void idle() {
      if (gen == _gen && state != null) state = state!.copyWith(busy: false);
    }

    final String path;
    try {
      final folder = editsFolderFor(
          ref.read(projectFileProvider).path, await ref.read(documentsRootProvider)());
      await Directory(folder).create(recursive: true);
      path = nextEditPath(folder, m.path);
    } catch (_) {
      idle();
      _hint.show(kEditSaveFailedHint);
      return false;
    }
    if (gen != _gen) return false;
    final r = await _engine.editSave(m.handle, path);
    void orphan() {
      try {
        File(path).deleteSync(); // New/Open cut the apply short: nothing uses it
      } catch (_) {}
    }

    if (gen != _gen) {
      if (r == 0) orphan();
      return false;
    }
    if (r != 0) {
      idle();
      _hint.show(kEditSaveFailedHint);
      return false;
    }
    final ok = await _repoint(m.target, m.path, path);
    if (gen != _gen) {
      if (!ok) orphan(); // a successful repoint references the file: keep it
      return false;
    }
    if (!ok) {
      idle();
      _hint.show(kEditLoadFailedHint);
      return false;
    }
    closeNow();
    _hint.show('Edição aplicada: ${path.split(RegExp(r'[\\/]')).last}');
    return true;
  }

  /// True (with a hint) when clip [id] is on a locked track.
  bool _lockedHint(int id) {
    final ps = ref.read(projectProvider.notifier);
    if (!ps.clipLocked(ps.resolve(id))) return false;
    _hint.show('Pista travada: destrave no menu da pista');
    return true;
  }

  void _repointFailed(String path) =>
      _hint.show('$kRepointFailedHint: ${path.split(RegExp(r'[\\/]')).last}');

  Future<bool> _repoint(AudioEditTarget t, String from, String to) async {
    final history = ref.read(historyProvider.notifier);
    if (history.busy && !await history.settled()) return false;
    try {
      if (t.clip case final id?) {
        final ps = ref.read(projectProvider.notifier);
        final before = ps.clipById(ps.resolve(id));
        if (before == null) return false;
        final made = await ps.repointClip(before.info.id, to);
        if (made < 0) return false;
        return await history.runLater(RepointClipCommand(id, before, to, onError: _repointFailed));
      }
      if (t.channel case final id?) {
        final rack = ref.read(channelRackProvider.notifier);
        if (!await rack.applySample(id, to)) return false;
        return await history.runLater(RepointChannelCommand(rack, id, from, to, onError: _repointFailed));
      }
    } on MusianLoadException {
      return false;
    }
    return false;
  }
}

final audioEditorProvider =
    NotifierProvider<AudioEditor, AudioEditorModel?>(AudioEditor.new);

/// Points one audio clip at an edited file. Recorded after the first repoint
/// already ran; undo re-points it at the original file and region.
class RepointClipCommand implements EditCommand, PendingCommand {
  RepointClipCommand(this.clipId, this.before, this.toPath, {this.onError});
  final int clipId;
  final ClipModel before;
  final String toPath;

  /// Called with the file that could not be loaded (undo/redo).
  final void Function(String path)? onError;
  bool _done = true;

  @override
  Future<void>? pending;

  @override
  bool apply(ProjectState s) {
    if (_done) {
      _done = false;
      return true;
    }
    pending = () async {
      try {
        await s.repointClip(s.resolve(clipId), toPath);
      } on MusianLoadException {
        onError?.call(toPath); // the clip keeps what it has
      }
    }();
    return true;
  }

  @override
  Future<void> revert(ProjectState s) async {
    try {
      await s.repointClip(s.resolve(clipId), before.path, region: before);
    } on MusianLoadException {
      onError?.call(before.path); // keeps the edit
    }
  }

  @override
  String get label => 'Edit audio';
}

/// Points one sampler channel at an edited file (see [RepointClipCommand]).
class RepointChannelCommand implements EditCommand, PendingCommand {
  RepointChannelCommand(this.rack, this.channelId, this.fromPath, this.toPath, {this.onError});
  final ChannelRack rack;
  final int channelId;
  final String fromPath, toPath;
  final void Function(String path)? onError;
  bool _done = true;

  @override
  Future<void>? pending;

  Future<void> _set(String p) async {
    try {
      await rack.applySample(channelId, p);
    } on MusianLoadException {
      onError?.call(p); // keeps what it has
    }
  }

  @override
  bool apply(ProjectState s) {
    if (_done) {
      _done = false;
      return true;
    }
    pending = _set(toPath);
    return true;
  }

  @override
  Future<void> revert(ProjectState s) => _set(fromPath);

  @override
  String get label => 'Edit audio';
}
