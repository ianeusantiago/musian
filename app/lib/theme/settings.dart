import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart' show OutputChoice, OutputMode, kSampleRates;
import '../state/app_settings.dart';
import 'musian_palette.dart';

const kMaxRecentProjects = 5;

/// Sections of the program's settings file.
const kGeneralSettings = 'general', kAudioSettings = 'audio', kFileSettings = 'files';

const kMinUiScale = .8, kMaxUiScale = 1.5;
const kMinUndoLevels = 20, kMaxUndoLevels = 1000;
const kMinAutosaveMinutes = 1, kMaxAutosaveMinutes = 30;
const kMinAutosaveKeep = 3, kMaxAutosaveKeep = 50;

/// What the program opens with.
enum StartWith { empty, last, template }

/// A folder the user may choose; the value is its key.
enum UserFolder { takes, projects, presets }

/// The settings of the program (Configurações), typed and in range. They live
/// in [appSettingsProvider], except [stretchSamplesToBpm]: that one belongs to
/// the open project.
class MusianSettings {
  const MusianSettings({
    this.themeId = MusianThemeId.labWhite,
    this.glassIntensity = 1.0,
    this.stretchSamplesToBpm = true,
    this.recentProjects = const [],
    this.latencyCompMs = 0,
    this.uiScale = 1.0,
    this.animations = true,
    this.undoLevels = 200,
    this.startWith = StartWith.empty,
    this.startTemplate = '',
    this.hints = true,
    this.output = const OutputChoice(),
    this.outputName = '',
    this.sampleRate = 48000,
    this.takesFolder,
    this.projectsFolder,
    this.presetsFolder,
    this.autosave = true,
    this.autosaveMinutes = 5,
    this.autosaveKeep = 10,
  });

  /// Manual recording latency compensation, -200..200 ms (added to the
  /// measured input + output latency).
  final int latencyCompMs;

  final MusianThemeId themeId;
  final double glassIntensity;
  final bool stretchSamplesToBpm;

  /// Recently saved/opened `.musian` files, newest first (max [kMaxRecentProjects]).
  final List<String> recentProjects;

  /// Size of the whole interface, [kMinUiScale]..[kMaxUiScale].
  final double uiScale;
  final bool animations;
  final int undoLevels;
  final StartWith startWith;

  /// Name of the template of [StartWith.template].
  final String startTemplate;

  /// Show what is under the mouse in the hint display.
  final bool hints;

  final OutputChoice output;

  /// Name of the chosen device, for when it is not there.
  final String outputName;

  /// Rate of the engine from the next start on.
  final int sampleRate;

  /// Null = the default ones.
  final String? takesFolder, projectsFolder, presetsFolder;

  final bool autosave;
  final int autosaveMinutes, autosaveKeep;

  String? folder(UserFolder f) => switch (f) {
        UserFolder.takes => takesFolder,
        UserFolder.projects => projectsFolder,
        UserFolder.presets => presetsFolder,
      };
}

T _named<T extends Enum>(List<T> all, String name, T fallback) =>
    all.where((e) => e.name == name).firstOrNull ?? fallback;

class SettingsNotifier extends Notifier<MusianSettings> {
  bool _stretch = true;
  List<String> _recent = const [];

  @override
  MusianSettings build() => _from(ref.watch(appSettingsProvider));

  MusianSettings _from(AppSettings s) {
    double real(String section, String key, double or, double min, double max) =>
        s.get(section, key, or).clamp(min, max).toDouble();
    int whole(String section, String key, int or, int min, int max) => s.get(section, key, or).clamp(min, max);
    String? path(UserFolder f) => switch (s.get(kFileSettings, f.name, '')) { '' => null, final v => v };
    final recent = s.strings(kFileSettings, 'recent').take(kMaxRecentProjects).toList(growable: false);
    if (!listEquals(recent, _recent)) _recent = recent; // the same list while it says the same
    final rate = s.get(kAudioSettings, 'rate', 48000);
    final device = s.get(kAudioSettings, 'device', '');
    return MusianSettings(
      themeId: _named(MusianThemeId.values, s.get(kGeneralSettings, 'theme', ''), MusianThemeId.labWhite),
      glassIntensity: real(kGeneralSettings, 'glass', 1, 0, 1),
      stretchSamplesToBpm: _stretch,
      recentProjects: _recent,
      latencyCompMs: whole(kAudioSettings, 'latencyComp', 0, -200, 200),
      uiScale: real(kGeneralSettings, 'scale', 1, kMinUiScale, kMaxUiScale),
      animations: s.get(kGeneralSettings, 'animations', true),
      undoLevels: whole(kGeneralSettings, 'undoLevels', 200, kMinUndoLevels, kMaxUndoLevels),
      startWith: _named(StartWith.values, s.get(kGeneralSettings, 'startWith', ''), StartWith.empty),
      startTemplate: s.get(kGeneralSettings, 'startTemplate', ''),
      hints: s.get(kGeneralSettings, 'hints', true),
      output: OutputChoice(
        deviceId: device.isEmpty ? null : device,
        mode: _named(OutputMode.values, s.get(kAudioSettings, 'mode', ''), OutputMode.shared),
        bufferFrames: whole(kAudioSettings, 'buffer', 0, 0, 1 << 16),
      ),
      outputName: s.get(kAudioSettings, 'deviceName', ''),
      sampleRate: kSampleRates.contains(rate) ? rate : 48000,
      takesFolder: path(UserFolder.takes),
      projectsFolder: path(UserFolder.projects),
      presetsFolder: path(UserFolder.presets),
      autosave: s.get(kFileSettings, 'autosave', true),
      autosaveMinutes: whole(kFileSettings, 'autosaveMinutes', 5, kMinAutosaveMinutes, kMaxAutosaveMinutes),
      autosaveKeep: whole(kFileSettings, 'autosaveKeep', 10, kMinAutosaveKeep, kMaxAutosaveKeep),
    );
  }

  AppSettingsStore get _store => ref.read(appSettingsProvider.notifier);
  void _general(String key, Object? v) => _store.set(kGeneralSettings, key, v);
  void _audio(String key, Object? v) => _store.set(kAudioSettings, key, v);
  void _files(String key, Object? v) => _store.set(kFileSettings, key, v);

  void setTheme(MusianThemeId id) => _general('theme', id.name);

  void setGlassIntensity(double v) => _general('glass', v.clamp(0.0, 1.0).toDouble());

  /// Of the open project (saved in it), not of the program.
  void setStretchSamplesToBpm(bool v) {
    _stretch = v;
    state = _from(ref.read(appSettingsProvider));
  }

  void setLatencyCompMs(int ms) => _audio('latencyComp', ms.clamp(-200, 200));

  /// In steps of 5 %.
  void setUiScale(double v) => _general('scale', (v.clamp(kMinUiScale, kMaxUiScale) * 20).round() / 20);

  void setAnimations(bool on) => _general('animations', on);
  void setUndoLevels(int n) => _general('undoLevels', n.clamp(kMinUndoLevels, kMaxUndoLevels));

  void setStartWith(StartWith w, {String? template}) {
    _general('startWith', w.name);
    if (template != null) _general('startTemplate', template);
  }

  void setHints(bool on) => _general('hints', on);

  /// Only remembers it: see `AudioOutput.choose`.
  void setOutput(OutputChoice c, {String name = ''}) {
    _audio('device', c.deviceId);
    _audio('deviceName', name.isEmpty ? null : name);
    _audio('mode', c.mode.name);
    _audio('buffer', c.bufferFrames);
  }

  void setSampleRate(int hz) => kSampleRates.contains(hz) ? _audio('rate', hz) : null;

  /// Null = the default one. No file is moved or deleted.
  void setFolder(UserFolder f, String? path) => _files(f.name, path);

  void setAutosave(bool on) => _files('autosave', on);
  void setAutosaveMinutes(int m) => _files('autosaveMinutes', m.clamp(kMinAutosaveMinutes, kMaxAutosaveMinutes));
  void setAutosaveKeep(int n) => _files('autosaveKeep', n.clamp(kMinAutosaveKeep, kMaxAutosaveKeep));

  /// Moves [path] to the front of the recent list (case-insensitive on Windows paths).
  void addRecentProject(String path) {
    final key = path.toLowerCase();
    _store.update(kFileSettings, 'recent', (old) => [
          path,
          if (old is List<Object?>)
            for (final p in old)
              if (p is String && p.toLowerCase() != key) p,
        ].take(kMaxRecentProjects).toList());
  }
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, MusianSettings>(SettingsNotifier.new);
