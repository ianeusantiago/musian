import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import 'app_settings.dart';
import 'project_state.dart';

const kBrowserSettings = 'browser';
const kPreviewBins = 240;

@immutable
class SamplePreviewState {
  const SamplePreviewState({this.path, this.playing = false, this.seconds = 0, this.overview, this.error});

  /// The file of the footer; null none.
  final String? path;
  final bool playing;

  /// Played so far.
  final double seconds;

  /// Null while it is read, and for an unreadable file.
  final FileOverview? overview;
  final String? error;

  SamplePreviewState _with({bool? playing, double? seconds, FileOverview? overview, String? error}) =>
      SamplePreviewState(
          path: path,
          playing: playing ?? this.playing,
          seconds: seconds ?? this.seconds,
          overview: overview ?? this.overview,
          error: error ?? this.error);
}

/// The file selected in the Browser: its waveform, and hearing it. The footer
/// calls [tick] while it plays.
class SamplePreview extends Notifier<SamplePreviewState> {
  void Function()? _cancel;

  EngineApi get _engine => ref.read(engineProvider);

  @override
  SamplePreviewState build() {
    ref.onDispose(() => _cancel?.call());
    return const SamplePreviewState();
  }

  bool get onClick => ref.read(appSettingsProvider).get(kBrowserSettings, 'previewOnClick', true);
  double get volume => ref.read(appSettingsProvider).get(kBrowserSettings, 'previewVolume', .8).clamp(0.0, 1.0);

  void setOnClick(bool on) => ref.read(appSettingsProvider.notifier).set(kBrowserSettings, 'previewOnClick', on);

  void setVolume(double v) {
    ref.read(appSettingsProvider.notifier).set(kBrowserSettings, 'previewVolume', v.clamp(0.0, 1.0));
    _engine.previewFileGain(volume);
  }

  /// Shows [path] in the footer.
  void select(String path) {
    if (state.path == path) return;
    _cancel?.call();
    final playing = state.playing;
    if (playing) _engine.previewFileStop();
    state = SamplePreviewState(path: path);
    final job = _engine.fileOverview(path, kPreviewBins);
    _cancel = job.cancel;
    job.result.then((o) {
      if (!ref.mounted || state.path != path || o == null) return;
      state = state._with(overview: o);
    }, onError: (_) {});
  }

  void play(String path) {
    select(path);
    final r = _engine.previewFile(path, volume);
    state = SamplePreviewState(
        path: path,
        playing: r == 0,
        overview: state.overview,
        error: switch (r) { 0 => null, -2 => 'Exportação em andamento', _ => _failed(-2) });
  }

  /// A click: plays from the start, or stops the one playing.
  void toggle(String path) => state.playing && state.path == path ? stop() : play(path);

  void stop() {
    if (!ref.mounted || !state.playing) return;
    _engine.previewFileStop();
    state = SamplePreviewState(path: state.path, overview: state.overview);
  }

  void tick() {
    if (!state.playing) return;
    final pos = _engine.previewFilePos();
    if (pos >= 0) {
      state = state._with(seconds: pos);
    } else {
      state = SamplePreviewState(
          path: state.path, overview: state.overview, error: pos < -1 ? _failed(pos.round()) : null);
    }
  }

  static String _failed(int code) => switch (code) {
        -2 => 'Arquivo não encontrado',
        -3 => 'Formato não suportado',
        _ => 'Arquivo de áudio danificado',
      };
}

final samplePreviewProvider = NotifierProvider<SamplePreview, SamplePreviewState>(SamplePreview.new);
