# Musian 13 — Automation clips Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Automation Clip (§13.1–13.2): right-click a knob/fader → "Criar clipe de automação"; the clip appears on the Playlist (and as an automation row in the Channel Rack); its curve of points (right-click adds a point, drag moves, mid-segment handle sets tension, point menu picks curve type / delete / type value) drives that parameter sample-accurately while SONG plays.

**Architecture:** Engine: an automation snapshot holds clips `{id, target, points[], start, length (ticks), muted}`; a target is a typed address `{kind, a, b, c}` (channel vol/pan/pitch, mixer insert vol/pan, insert fx slot param, synth param, master vol). Per block, for each active clip under the playhead the engine evaluates the curve at block start (control rate, every 64 frames within the block) and writes the value through the same ramped parameter paths the UI uses (10 ms ramps are replaced by the per-64-frame interpolation while automated). Points are in clip-local ticks with value 0..1, a tension −1..1 and a curve type: Single (default, tension-shaped), Double (S), Hold, Stairs, Smooth stairs, Pulse, Wave, Half sine. Outside clips the parameter keeps the last automated value (FL default). App: the knob context menu gets "Criar clipe de automação"; automation clips are Playlist clips (paint/move/resize/slice/delete/mute/duplicate like pattern clips, ticks), drawn as their curve; double-click opens the Automation editor window (WindowKind.automation) with the point editor. Knobs under automation show the live value and a small marker.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §13.1–13.2.

## Global Constraints

- New clip: length = 4 bars by default (or the current pattern length if larger), 2 points at the current knob value (flat line), name "<Parâmetro> (<dono>)", e.g. "Volume (Kick)", colour of automation clips (purple tone from MusianPalette), placed on the first free Playlist track at the song position (playhead bar, snapped).
- Point editor: right-click empty → add point; left-drag point moves (time snapped to the Playlist snap unless Alt; value free; first/last point times clamped to the clip); drag tension handle vertically → tension −1..1; double-click handle → tension 0; right-click point → menu: Single curve, Double curve, Hold, Stairs, Smooth stairs, Pulse, Wave, Half sine, "Digitar valor…", "Apagar"; at least 2 points always (delete disabled at 2).
- Curve math (value between point i and i+1, x = 0..1 within the segment): Single: tension-shaped power curve (t=0 linear); Double: S-curve with tension sharpness; Hold: value of point i; Stairs: 4 steps × (1+|tension|·12) quantised linear; Smooth stairs: same with smoothed steps; Pulse: square alternating between the two values, count from tension; Wave: sine wobble around the line, count from tension; Half sine: half-sine ease. Same formulas in engine and app drawing (shared test vectors).
- Targets this plan: channel volume, pan, pitch; mixer insert volume, pan (incl. Master); effect slot params; synth params. Values 0..1 normalised, mapped through each parameter's existing range.
- SONG only: automation runs while SONG plays and when seeking (value at the new position is applied). PAT mode does not run automation. Export renders automation (same path). Moving the knob by hand while an automation clip is under the playhead changes the knob until the next control tick (FL behaviour).
- Several clips targeting the same parameter: the one on the lowest track wins where they overlap.
- Deleting the target (channel, effect slot, insert reset) removes its automation clips (undoable together). Channel/insert aliases resolved like pattern data.
- `.musian`: `automation:[{id,name,target:{kind,a,b,c},points:[{t,v,tension,type}],}]`, track clips `{type:"automation", automation, startTicks, lengthTicks, offsetTicks, muted}`. Old files load with none. Every edit undoable; desktop look, both themes, hints in Portuguese; no GUI automation for checks; never push unless asked.

## Review Focus

1. A curve with Hold/Pulse at a segment boundary inside a block produces the jump at the right 64-frame tick, not one block late.
2. Seeking/looping into the middle of a clip applies the correct value immediately (no ramp from the old value lasting more than one control tick).
3. Automated fx/synth params on a deleted then undone channel/slot come back with their clip.
4. Export output with automation equals live SONG playback of the same range.
5. Point editor with 2 points at the same time (vertical jump) evaluates deterministically (later point wins after the time).

---

### Task 1: Engine automation clips

**Files:** create `engine/src/core/automation.{h,cpp}` (curve eval, clip set snapshot), modify `engine/src/engine.{h,cpp}` (apply per control tick in SONG, seek apply, export path), mixer/channel/fx/synth param setters for automation writes (no 10 ms ramp while automated: per-tick linear interpolation), C API header + impl. Tests `engine/tests/automation_test.cpp`, extend `export_test.cpp`.

**Interfaces (C API):** `int musian_automation_create(musian_engine*, int kind, int a, int b, int c)` → id or −1 (bad target); `int musian_automation_set_points(…, int id, const float* t /*ticks*/, const float* v, const float* tension, const int* type, int count)`; `int musian_automation_delete(…, int id)`; `int musian_add_automation_clip(…, int track, int id, int64 startFrame, int64 lengthFrames, int64 offsetFrames)` → clip id (region/mute/move/remove via existing clip calls); `float musian_automation_eval(int type, float tension, float v0, float v1, float x)` (pure, for app drawing/tests); `float musian_automation_value(…, int kind, int a, int b, int c)` (current applied value, −1 if not automated). Target kinds documented in the report.

- [ ] Step 1 (RED): eval test vectors for all 8 types at x = 0, .25, .5, .75, 1 with tensions −1/0/1; flat clip holds a value; ramp clip on channel volume produces the expected gain per 64-frame tick (render a DC sample); Hold jump lands on the right tick inside a block; seek into mid-clip applies immediately; loop region wraps correctly; overlap → lowest track wins; clip end keeps last value; muted clip ignored; PAT mode ignores automation; insert vol, fx param (filter cutoff), synth param targets all respond; delete automation removes its clips; export equals renderOffline with automation; coincident points deterministic.
- [ ] Step 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win`). Step 5: commit `feat(engine): automation clips`.

### Task 2: App automation clips and editor

**Files:** create `app/lib/state/automation.dart`, `app/lib/ui/automation/automation_window.dart` (point editor), `app/lib/ui/automation/curve_painter.dart`; modify knob/fader widgets (context menu "Criar clipe de automação", automated marker + live value), Playlist (automation clips: paint/move/resize/slice/delete/mute/duplicate, curve drawn inside), Channel Rack (automation rows shown, no steps), window manager (WindowKind.automation), engine bindings + FakeEngine, document + replay, history, channel/fx/insert delete paths. Tests `app/test/automation_test.dart`, extend document/playlist tests.

- [ ] Step 1 (RED, FakeEngine): create from a channel volume knob → clip "Volume (Kick)" on first free track at the playhead bar, 2 points at the knob value, engine create + set_points + add clip with frames from BPM; point add/move (snap, Alt bypass, clamp)/tension drag/double-click reset/type menu/type value/delete (blocked at 2) all undoable and sent to engine; curve painter uses the eval formula (golden values); clip move/resize/slice/mute/duplicate/delete undoable; BPM change keeps ticks; deleting a channel removes its automation clips and undo restores both (alias-resolved); fx slot removal and synth channel delete same; document round trip; old document loads without automation; knob shows automated marker.
- [ ] Step 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): automation clips and curve editor`.
