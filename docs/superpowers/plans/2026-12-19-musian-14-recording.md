# Musian 14 — Audio recording Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's audio recording (§14): choose an input (microphone / line) on a Mixer insert, arm the insert, press Record + Play, and the take lands on the Playlist as an audio clip at the position recording started, latency-compensated, with input monitoring.

**Architecture:** Engine: a `WasapiCapture` device (shared mode, event-driven, its own thread) opened on the chosen endpoint; captured frames (converted to float, resampled to the engine rate if needed with the existing resampler) go through a lock-free SPSC ring into the audio thread, which feeds them to the insert that has that input selected (pre-fx, so monitoring hears the insert's effects) and, while recording, into a second SPSC ring drained by a writer thread that streams a WAV (32-bit float, mono or stereo per input) under the project's `Gravações` folder next to the project (or Documents\Musian\Gravações when unsaved). Recording start/stop frames are captured on the audio thread in timeline frames; the clip offset compensates input + output latency reported by WASAPI. App: Mixer insert gets an input selector ("Entrada: nenhuma / <dispositivo> canal 1 / 2 / estéreo") and an arm button (red); the transport Record button (and R key — FL) arms recording; Play while armed records; Stop ends the take, the WAV is loaded as a sample and placed as an audio clip on the first free track at the start position. Count-in optional (1 bar, metronome).

**Tech Stack:** C++20 engine (WASAPI IAudioClient capture), dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §14 (Áudio).

## Global Constraints

- Inputs: list WASAPI capture endpoints (friendly names); each offers "canal 1", "canal 2" (if ≥2 ch) and "estéreo"; default device marked "(padrão)". An insert's input persists in `.musian` by device id + channel mode; missing device on load → input shows "(desconectado)", no crash.
- Master (insert 0) cannot take an input (FL advice: never record through Master).
- Monitoring: when an insert has an input, the input is heard through that insert while armed (FL default "monitor when armed"); toggle "Monitorar" per insert. Not monitored when not armed.
- Recording: only armed inserts with an input record; multiple armed inserts record simultaneously, one file each. Starts at Play while Record is on (count-in 1 bar if "Contagem" is on, then recording starts at the original play position); Stop or reaching the song end with loop off ends it. Loop on: one continuous take (no takes/comping this plan).
- Files: `<projeto>/Gravações/<Insert name>_<n>.wav` (n increments, never overwrite), float 32, source channel count; atomic (.tmp → rename on stop). Saved projects include recorded files like other samples (zip on save, as today).
- Latency: clip start = record start timeline frame; clip offset = input latency + output latency frames (from WASAPI stream latency + device period), so the take lines up with what the user heard. A manual "Compensação (ms)" setting (−200..200, default 0) adds to it.
- Engine audio thread: no allocation, no locks, no I/O; capture and writer threads own their resources; ring overflow drops frames and increments a counter exposed to the app (hint "Gravação perdeu áudio — aumente o buffer").
- Recorded clip: normal audio clip (stretch off for recorded clips regardless of the stretch default), undoable as one step ("Gravar"); undo deletes the clip but keeps the file (FL keeps takes).
- Export never includes live input; metronome/count-in never recorded.
- Desktop look, both themes, hints in Portuguese; no GUI automation for checks (ask the user); microphone permission errors → hint "Sem acesso ao microfone — verifique a privacidade do Windows". Never push unless asked.

## Review Focus

1. Capture rate differs from engine rate (44.1 vs 48 kHz) → recorded file is at engine rate, correct pitch/length.
2. Device unplugged mid-recording → recording stops cleanly, partial take kept and placed, hint shown, no hang.
3. Recording while playing back existing clips: the take aligns with playback after latency compensation (loopback test with a synthetic delay).
4. Stop pressed during count-in → nothing recorded, no empty file left.
5. Long take (30 min) streams with bounded memory.

---

### Task 1: Engine capture, monitoring and recording

**Files:** create `engine/src/platform/wasapi_capture.{h,cpp}`, `engine/src/core/input_bus.{h,cpp}` (rings, per-insert input routing, monitoring), `engine/src/record/recorder.{h,cpp}` (writer thread, WAV via existing WavWriter streaming); modify `engine/src/engine.{h,cpp}`, mixer (insert input injection pre-fx), C API header + impl, CMakeLists (link ole32/avrt already used). Tests `engine/tests/recording_test.cpp` using an injectable fake capture source (no real device in tests).

**Interfaces (C API):** `int musian_input_device_count(…)`, `int musian_input_device_info(…, int index, char* idBuf, int idLen, char* nameBuf, int nameLen, int* channels, int* isDefault)`; `int musian_insert_set_input(…, int insert, const char* deviceIdUtf8 /*null = none*/, int mode /*0 ch1,1 ch2,2 stereo*/)` → 0 / −1 bad insert (incl. 0) / −2 device missing / −3 access denied; `int musian_insert_arm(…, int insert, int armed)`; `int musian_insert_monitor(…, int insert, int on)`; `int musian_record_set(…, int on, int countIn)`; `int musian_record_state(…)` (0 idle, 1 count-in, 2 recording, 3 finished, 4 error); `int musian_record_takes(…, char* buf, int len)` (newline list `insert|path|startFrame|offsetFrames|channels`); `int64 musian_record_dropped(…)`; `int musian_set_latency_comp_ms(…, int ms)`. Test hook to inject a fake capture source with chosen rate/channels/latency.

- [ ] Step 1 (RED): fake source sine at 44.1 k into 48 k engine → file at 48 k, frequency correct ±0.5 %; stereo/mono modes pick the right channels; monitoring audible only when armed + monitor on, through the insert's fx; Master input refused; two armed inserts → two files, same start; count-in 1 bar then start frame = original play position; stop during count-in → no file; take start/offset include fake latency + comp ms; ring overflow counted, no crash; source "unplugged" mid-take → state finished, partial file valid; 30-min fake take memory bounded; file names increment, no overwrite; export excludes input.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): audio input capture, monitoring and recording`.

### Task 2: App inputs, arm, record and clip placement

**Files:** create `app/lib/state/recording.dart`; modify Mixer insert strip (input selector, arm button, monitor toggle), transport (Record button state, R shortcut, count-in toggle "Contagem"), settings (Compensação ms), engine bindings + FakeEngine, project_state (place take as audio clip: stretch off), document + replay (insert input by device id/mode; recordings bundled as samples), history ("Gravar" command), hints. Tests `app/test/recording_test.dart`.

- [ ] Step 1 (RED, FakeEngine): input list shows devices with "(padrão)"; Master has no selector; selecting an input calls set_input, errors map to hints (missing / access denied); arm/monitor toggles; R toggles Record; Play while armed+Record → state polled; Stop → takes read, each loaded as sample and placed on first free track at start frame (ticks from BPM) with offset, stretch off, one undo step "Gravar" (undo removes clips, keeps files); count-in toggle passed; dropped counter > 0 shows hint; document round trip of insert inputs, missing device shows "(desconectado)"; save bundles recorded files.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): audio recording (inputs, arm, takes on Playlist)`.
