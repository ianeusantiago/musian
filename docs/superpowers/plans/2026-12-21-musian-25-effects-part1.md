# Musian 25 — Effects part 1: parametric EQ, multiband compressor, gate, transient shaper Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** Four new mixer effects (guide §19.1, §19.2) with effect windows.

**Architecture:** New `Effect` subclasses. Fixed ids: **7 Parametric EQ, 8 Multiband, 9 Gate, 10 Transient** (ids 11–16 belong to plan 26: report -1/null for them; size the count table for all 17). `Effect::kMaxParams` rises to 32; first verify every place that packs or validates a param index (automation targets, C API, `.musian`, snapshots) supports it.
- EQ: 7 bands × (type, freq 20–20k, gain ±18 dB, Q 0.1–18) = 28 params + output gain ±18 dB = 29. Types: off, low-pass, high-pass, band-pass, notch, low shelf, high shelf, bell. Default: bands flat, output bit-transparent when every band is neutral.
- Multiband: 3 bands, Linkwitz–Riley 24 dB/oct crossovers with phase-compensated sum; low/high crossover freq; per band threshold, ratio, gain; shared attack, release; output ceiling limiter gain. With ratio 1 and gain 0 the magnitude response is flat within ±0.1 dB.
- Gate: threshold, range, attack, hold, release, sidechain on/off (same sidechain path as Compressor), hysteresis 3 dB.
- Transient: attack ±100 %, sustain ±100 %, output gain; level-independent (fast/slow envelope difference).

## Global Constraints

- Existing effects, projects and golden renders stay bit-identical; `.musian` files saved before this plan load unchanged.
- Audio thread: no allocation, locks or I/O; all buffers allocated in prepare(). Export == realtime; output independent of block size.
- Parameters normalised 0..1, mapped to units in the engine and mirrored exactly in app/lib/state/effects.dart; smoothed, no clicks; no NaN/denormals on silence or full-scale input; stable at 44.1/48/96 kHz.
- Never use the names Image-Line, Fruity, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars or ripples); Lab White and Smoke themes; flat circular purple knobs; Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push.
- Runs in parallel with other branches: touch only the files listed; keep edits to shared registries (fx_factory, effects.dart, CMakeLists.txt, musian_engine.h) minimal and additive.

## Review Focus

1. EQ band sweep by automation at Q 18 and +18 dB: no clicks, no blow-up.
2. EQ low-pass near Nyquist at 44.1 kHz: stable, finite.
3. Multiband summed flat across both crossovers, also when the two crossover frequencies are automated past each other.
4. Gate with a signal hovering at the threshold: no chatter.
5. A project with a 29-param EQ saves, reloads and automates param 28.

### Task 1: Engine effects

**Files:** create engine/src/fx/{param_eq,multiband,gate,transient}.{h,cpp}, engine/tests/fx_part1_test.cpp; modify effect.h (kMaxParams), fx_factory.{h,cpp}, musian_engine.h (docs only), engine/CMakeLists.txt.

- [ ] RED: measured magnitude response per EQ type against the analytic biquad (±0.2 dB), neutral transparency, multiband flat sum and per-band gain reduction, gate open/hold/close timing and sidechain, transient boost/cut on a click+tail signal, block-size independence, stability cases of Review Focus. Show failing output.
- [ ] Implement → GREEN with full ctest. Commit `feat(engine): parametric EQ, multiband, gate and transient effects`.

### Task 2: App effect windows

**Files:** modify app/lib/state/effects.dart, app/lib/ui/fx/effect_window.dart; create app/lib/ui/fx/param_eq_view.dart; test app/test/fx_part1_test.dart.

- [ ] RED: param specs mirror engine counts/defaults/units; EQ curve view: drag a band point (x = freq, y = gain), wheel = Q, right-click = band type menu, double-click resets, one undo per gesture; response curve computed from the same formulas; other three use the generic knob layout grouped by band; `.musian` round trip; automation menu works for param > 7.
- [ ] Implement → GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`). Commit `feat(app): parametric EQ, multiband, gate and transient windows`.
