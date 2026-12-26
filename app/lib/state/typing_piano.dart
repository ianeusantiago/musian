import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_api.dart';
import '../ui/controls/typing.dart';
import '../ui/windows/window_manager.dart';
import 'app_settings.dart';
import 'channel_rack.dart';
import 'hint.dart';
import 'midi_input.dart';
import 'music_theory.dart';
import 'notes.dart';
import 'piano_roll_view.dart';
import 'project_state.dart';

const kTypingSettings = 'typing';
const kSelectChannelHint = 'Selecione um canal';

/// Semitones from the Z key's note, by where the key sits on the keyboard.
final Map<PhysicalKeyboardKey, int> kTypingKeys = {
  for (final (i, k) in const [
    PhysicalKeyboardKey.keyZ, PhysicalKeyboardKey.keyS, PhysicalKeyboardKey.keyX, PhysicalKeyboardKey.keyD,
    PhysicalKeyboardKey.keyC, PhysicalKeyboardKey.keyV, PhysicalKeyboardKey.keyG, PhysicalKeyboardKey.keyB,
    PhysicalKeyboardKey.keyH, PhysicalKeyboardKey.keyN, PhysicalKeyboardKey.keyJ, PhysicalKeyboardKey.keyM,
    PhysicalKeyboardKey.comma, PhysicalKeyboardKey.keyL, PhysicalKeyboardKey.period, //
  ].indexed)
    k: i,
  for (final (i, k) in const [
    PhysicalKeyboardKey.keyQ, PhysicalKeyboardKey.digit2, PhysicalKeyboardKey.keyW, PhysicalKeyboardKey.digit3,
    PhysicalKeyboardKey.keyE, PhysicalKeyboardKey.keyR, PhysicalKeyboardKey.digit5, PhysicalKeyboardKey.keyT,
    PhysicalKeyboardKey.digit6, PhysicalKeyboardKey.keyY, PhysicalKeyboardKey.digit7, PhysicalKeyboardKey.keyU,
    PhysicalKeyboardKey.keyI, PhysicalKeyboardKey.digit9, PhysicalKeyboardKey.keyO, PhysicalKeyboardKey.digit0,
    PhysicalKeyboardKey.keyP, //
  ].indexed)
    k: 12 + i,
};

@immutable
class TypingPianoState {
  const TypingPianoState({this.on = false, this.base = 60, this.scaleLock = false});

  /// Not remembered between starts.
  final bool on;

  /// Pitch of the Z key (a C); the Q key is an octave above.
  final int base;

  /// Notes go to the nearest one of the Piano Roll's scale.
  final bool scaleLock;
}

/// The PC keyboard as a piano (Ctrl+T). It gets the keys before every panel:
/// while on, letters play and no bare-letter shortcut runs. Text fields and
/// anything with Ctrl, Alt or Shift are left alone.
class TypingPiano extends Notifier<TypingPianoState> {
  static const _minBase = 12, _maxBase = 96;

  EngineApi get _engine => ref.read(engineProvider);

  /// Keys down -> the channel and pitch each one plays.
  final _held = <PhysicalKeyboardKey, (int, int)>{};
  late final AppLifecycleListener _window;

  @override
  TypingPianoState build() {
    // Without the window no key-up arrives.
    _window = AppLifecycleListener(onStateChange: (s) {
      if (s != AppLifecycleState.resumed) releaseAll();
    });
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    ref.onDispose(() {
      _window.dispose();
      FocusManager.instance.removeEarlyKeyEventHandler(_key);
    });
    ref.listen(appSettingsProvider.select((s) => s.get(kTypingSettings, 'scaleLock', false)), (_, on) {
      state = TypingPianoState(on: state.on, base: state.base, scaleLock: on);
    });
    return TypingPianoState(scaleLock: ref.read(appSettingsProvider).get(kTypingSettings, 'scaleLock', false));
  }

  void toggle() {
    releaseAll();
    final on = !state.on;
    state = TypingPianoState(on: on, base: state.base, scaleLock: state.scaleLock);
    ref.read(midiInputsProvider.notifier).keepPolling(this, on);
    ref.read(hintProvider.notifier).show(on
        ? 'Teclado do PC ligado: Z e Q começam as oitavas, - e = mudam a oitava'
        : 'Teclado do PC desligado');
  }

  void setScaleLock(bool on) => ref.read(appSettingsProvider.notifier).set(kTypingSettings, 'scaleLock', on);

  void octave(int by) {
    final base = (state.base + 12 * by).clamp(_minBase, _maxBase);
    state = TypingPianoState(on: state.on, base: base, scaleLock: state.scaleLock);
    ref.read(hintProvider.notifier).show('Teclado do PC: ${noteName(base)} a ${noteName((base + 28).clamp(0, kMaxPitch))}');
  }

  /// Ends every note a key holds.
  void releaseAll() {
    for (final n in {..._held.values}) {
      _engine.liveNoteOff(n.$1, n.$2);
    }
    _held.clear();
  }

  void _release(PhysicalKeyboardKey k) {
    final n = _held.remove(k);
    // Two keys may be on one note (scale lock): the last one ends it.
    if (n != null && !_held.containsValue(n)) _engine.liveNoteOff(n.$1, n.$2);
  }

  KeyEventResult _key(KeyEvent e) {
    final k = e.physicalKey;
    if (e is KeyUpEvent) {
      if (!_held.containsKey(k)) return KeyEventResult.ignored;
      _release(k);
      return KeyEventResult.handled;
    }
    if (!state.on || isTypingText) return KeyEventResult.ignored;
    // Exportar is modal: a note may be written into the pattern (step edit).
    if (ref.read(windowManagerProvider).any((w) => w.kind == WindowKind.export)) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed || kb.isShiftPressed) return KeyEventResult.ignored;
    if (k == PhysicalKeyboardKey.minus || k == PhysicalKeyboardKey.equal) {
      if (e is KeyDownEvent) octave(k == PhysicalKeyboardKey.equal ? 1 : -1);
      return KeyEventResult.handled;
    }
    final semis = kTypingKeys[k];
    if (semis == null) {
      final letter = e.logicalKey.keyLabel;
      return letter.length == 1 && letter.toUpperCase() != letter.toLowerCase()
          ? KeyEventResult.handled // its shortcut is off
          : KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) _play(k, semis);
    return KeyEventResult.handled;
  }

  void _play(PhysicalKeyboardKey k, int semis) {
    final ch = ref.read(selectedChannelModelProvider);
    if (ch == null || ch.isUnknown) {
      ref.read(hintProvider.notifier).show(kSelectChannelHint);
      return;
    }
    var pitch = state.base + semis;
    if (state.scaleLock) {
      final v = ref.read(pianoRollViewProvider);
      pitch = snapToScale(pitch, v.scaleRoot, v.scale);
    }
    if (pitch > kMaxPitch) return;
    _release(k); // its key-up was lost
    if (_engine.liveNoteOn(ch.id, pitch, kDefaultVelocity)) _held[k] = (ch.id, pitch);
  }
}

final typingPianoProvider = NotifierProvider<TypingPiano, TypingPianoState>(TypingPiano.new);
