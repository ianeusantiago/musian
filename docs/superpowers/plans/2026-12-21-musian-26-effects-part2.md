# Musian 26 — Effects part 2: chorus, flanger, phaser, saturation, bitcrusher, utility Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** Six new mixer effects (guide §19.4, §19.5, §19.7) with effect windows.

**Architecture:** New `Effect` subclasses, at most 8 params each (do not change `kMaxParams`; plan 25 does). Fixed ids: **11 Chorus, 12 Flanger, 13 Phaser, 14 Saturation, 15 Bitcrusher, 16 Utility** (ids 7–10 belong to plan 25: report -1/null for them; size the count table for all 17).
- Chorus: rate 0.05–8 Hz, depth, delay 5–40 ms, voices 1–4, stereo spread, mix inside the effect stays 50/50 at default.
- Flanger: rate, depth, delay 0.1–10 ms, feedback ±95 %, stereo phase 0–180°.
- Phaser: rate, depth, centre freq, stages 2/4/6/8/10/12, feedback 0–95 %, stereo phase.
- Saturation: drive 0–36 dB, type (tape, tube, soft clip, hard clip), tone, output; 2× oversampling around the shaper; DC-free.
- Bitcrusher: bits 1–16, sample-rate reduction 1–50×, dither on/off, output. 16 bits and 1× is near-transparent.
- Utility: gain ±24 dB, pan, width 0–200 %, mono, invert L, invert R, swap L/R. Defaults bit-transparent.
- LFOs are free-running from reset() and advance per sample; interpolated delay lines are allocated in prepare().

## Global Constraints

- Existing effects, projects and golden renders stay bit-identical; `.musian` files saved before this plan load unchanged.
- Audio thread: no allocation, locks or I/O; all buffers allocated in prepare(). Export == realtime; output independent of block size.
- Parameters normalised 0..1, mapped to units in the engine and mirrored exactly in app/lib/state/effects.dart; smoothed, no clicks; no NaN/denormals on silence or full-scale input; stable at 44.1/48/96 kHz.
- Never use the names Image-Line, Fruity, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars or ripples); Lab White and Smoke themes; flat circular purple knobs; Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push.
- Runs in parallel with other branches: touch only the files listed; keep edits to shared registries (fx_factory, effects.dart, CMakeLists.txt, musian_engine.h) minimal and additive.

## Review Focus

1. Flanger at 95 % feedback for 60 s at full scale: bounded, no NaN; tail decays to silence.
2. Changing chorus voices or phaser stages while audio plays: no click above -40 dBFS.
3. Bitcrusher rate reduction with odd block sizes: identical output.
4. Saturation on asymmetrical type: no DC offset after 1 s.
5. Utility width 0 % then mono plus invert L: defined result (silence), documented order of operations.

### Task 1: Engine effects

**Files:** create engine/src/fx/{chorus,flanger,phaser,saturation,bitcrusher,utility}.{h,cpp}, engine/tests/fx_part2_test.cpp; modify fx_factory.{h,cpp}, musian_engine.h (docs only), engine/CMakeLists.txt.

- [ ] RED: modulation present and at the right rate, notch count for phaser stages, stereo behaviour, harmonic content and aliasing of saturation vs non-oversampled, quantisation levels, utility matrix, transparency at neutral settings, block-size independence, Review Focus 1–5. Show failing output.
- [ ] Implement → GREEN with full ctest. Commit `feat(engine): chorus, flanger, phaser, saturation, bitcrusher and utility`.

### Task 2: App effect windows

**Files:** modify app/lib/state/effects.dart, app/lib/ui/fx/effect_window.dart (only if the generic layout needs it); test app/test/fx_part2_test.dart.

- [ ] RED: specs mirror engine counts/defaults/units, toggles render as switches, stepped params show names, `.musian` round trip, effect picker lists them grouped by category.
- [ ] Implement → GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commit `feat(app): modulation, colour and utility effect windows`.
