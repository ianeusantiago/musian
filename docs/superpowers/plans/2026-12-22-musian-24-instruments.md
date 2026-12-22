# Musian 24 — Native instruments: kick, three oscillators, drum pads Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** Three new channel instruments (guide §17, §17.1, §17.2) next to the Sampler and the Musian Synth: **Musian Kick**, **Tri Osc** and **Drum Pads**.

**Architecture:** An `Instrument` interface (`engine/src/instruments/instrument.h`) with what `SynthEngine` already offers the engine: setParam/automateParam, noteOn/slide, releaseAll, resetVoices, fadeOutAll, setPitchOffset, render, rising, beginExport/endExport. `SynthEngine` implements it without any change in sound, and engine.cpp talks to the interface instead of `synth`. A factory by stable type id: 1 Synth (existing), 2 Kick, 3 Tri Osc, 4 Drum Pads. Parameters are normalised 0..1 like the synth's, with formulas mirrored in the app.

Decisions:
- **Musian Kick:** max frequency 100 Hz-4 kHz, min frequency 20-200 Hz, frequency decay, volume decay, hold, click level and tone, distortion, output, key tracking on/off (C5 = as set), velocity. Mono with a 2 ms retrigger crossfade. Sine core with phase reset; oversampled distortion.
- **Tri Osc:** 3 oscillators, each: wave (sine, triangle, square, saw, rounded saw, noise), volume, pan, coarse ±24, fine ±100, phase offset 0-360°, stereo detune, stereo phase, invert; global phase randomness and "Osc 3 modula 1 e 2" (AM). Band-limited. 16 voices. No filter or envelope of its own: it uses the channel's INS tab (volume, pan, pitch, Mod X/Y envelopes, LFOs and channel filter of plan 17), so that per-voice processing has to become reusable outside the sampler with bit-identical sampler output.
- **Drum Pads:** 16 pads from C5 up (note = pad, changeable per pad), each with volume, pan, tune ±24, decay, choke group 0-16 and a source: a synthesised piece (kick, snare, clap, closed hat, open hat, tom, rim, cowbell, crash, shaker; tone and character knobs) or up to 4 sample layers switched by velocity. Default kit: synthesised, usable at once. Per-pad output insert (default: the channel's).
- Samples of pads load on the control/worker thread like channel samples, resampled, handed over lock-free; missing files are kept as missing (never dropped on save), embedded in the `.musian` zip like any sample.
- Automation kind 20 = instrument parameter (a = channel, b = parameter); the synth keeps its existing kind. Kinds 21-24 stay free.
- Document: channel `kind: "instrument"`, `instrument: "kick" | "triosc" | "drumpads"`, `params`, and `pads` for Drum Pads. The synth keeps `kind: "synth"`.

## Global Constraints

- Projects saved before this plan load and sound exactly as before (golden renders bit-identical when no new feature is used). Unknown or missing optional fields fall back to defaults. Do NOT bump the document format version: the integration step does it once for the whole wave.
- Audio thread: no allocation, locks or I/O; lock-free snapshots and SPSC queues as today. Export == realtime, independent of block size and of what played before; beginExport/endExport must cover any new state.
- Every edit is one undo step (also when a drag is interrupted: window closed, undo, target removed), marks the project dirty, and survives save, autosave, recovery and templates.
- Never use the names Image-Line, Fruity, FPC, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars, tooltips with ripples); Lab White and Smoke themes; flat circular knobs (VOL yellow, PITCH purple, SWING orange, others purple); Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push. Do not commit generated plugin files.
- Three branches run in parallel (23 mixer-extras, 24 instruments, 28 browser): keep edits to shared files minimal and additive. Reserved automation kinds: 23 uses 15-19, 24 uses 20-24.
- Scratch files only in your own scratchpad subfolder, absolute paths, private TMP/TEMP for tests.

## Review Focus

1. The refactor of the synth and of the sampler's INS processing: golden renders bit-identical, no added allocation or virtual call per sample.
2. Kick at 20 Hz min, long decay, fast rolls (1/64 at 200 BPM): no clicks, no DC, bounded output.
3. Tri Osc aliasing at C9 with saw and square under -60 dB; phase offsets exact at note start.
4. Drum Pads: 16 pads x 4 layers at 1/64 rolls, choke across pads in the same frame, swap a pad's sample while it plays, delete the channel while loading.
5. Per-note properties (fine pitch, pan, release, slide, porta, Mod X/Y), NoteFx (arp, echo), layers, wrapped steps and export work for all three.

### Task 1: Engine

**Files:** create engine/src/instruments/*, tests engine/tests/{instrument_refactor,kick,triosc,drumpads}_test.cpp; modify engine.{h,cpp}, sampler.{h,cpp} (INS reuse), synth_engine.h, engine_c_api.cpp, musian_engine.h, CMakeLists.txt.

- [ ] Goldens of today's synth and sampler first, then the refactor. Commit `refactor(engine): instrument interface`.
- [ ] RED then implement each instrument with its own commit: `feat(engine): kick instrument`, `feat(engine): three-oscillator instrument`, `feat(engine): drum pads`. C API: `musian_add_instrument_channel(e, type)`, `musian_instrument_param/get`, `musian_pad_set_layer(e, channel, pad, layer, path, vel_lo, vel_hi)`, `musian_pad_clear_layer`, `musian_pad_set_insert`, a per-pad preview.
- [ ] Full ctest, MSVC.

### Task 2: App

**Files:** create app/lib/state/instruments.dart (registry: stable id, Portuguese name, category, param specs, presets, add function), app/lib/ui/instruments/{kick,triosc,drum_pads}_window.dart; modify channel_rack.dart, document.dart, musian_file.dart (pad samples in the zip), automation targets, rack "+" menu, window manager; test app/test/instruments_test.dart.

- [ ] RED then implement: windows in the plastic/glass style (kick with a live pitch and volume curve; Tri Osc with three oscillator rows and wave pictures; Drum Pads with a 4x4 grid, velocity by click height, pad editor on the right, drop a sample on a pad); 5 or more factory presets per instrument and three drum kits; INS and Misc tabs of channel settings for Tri Osc, Misc for all; piano roll shows pad names on the keys for Drum Pads; replace instrument keeps notes and steps; unknown instrument in a file is kept as an empty channel with a hint, never dropped.
- [ ] GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commits `feat(app): …`.
