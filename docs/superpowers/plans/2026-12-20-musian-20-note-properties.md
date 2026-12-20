# Musian 20 — Per-note properties, slide and portamento Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's per-note properties (guide §8.3, §8.4): each Piano Roll note gets **PAN, VEL, REL (release), MOD X, MOD Y, fine pitch, slide, porta, color group**; the bottom property lane switches between Velocity, Pan, Fine pitch, Release, Mod X, Mod Y; double-click on a note opens its properties panel; **Slide notes** (S) glide the pitch of overlapping notes to the slide note's pitch over the overlap; **Portamento notes** (O) glide quickly from the previous note; up to 16 color groups make slides independent; slide/porta tools in the tool strip.

**Architecture:** Engine: extend `Note` with `pan −1..1 (0)`, `release 0..1 (0.5 = channel default)`, `modX −1..1 (0)`, `modY −1..1 (0)`, `finePitch −1..1 (0; ±1 = ±100 cents)`, `slide bool`, `porta bool`, `color 0..15`. New C API `musian_set_channel_notes_ex(_in)` taking a packed struct array (versioned struct with size field) — the old API stays and maps to defaults. Sampler and synth voices: per-note pan adds to channel pan (clamped), release scales the volume-envelope release (sampler INS volume env, synth amp env: ×(0.25..4) mapped from 0..1, 0.5 = ×1), modX/modY offset the sampler's Mod X/Mod Y (synth: modX → filter cutoff offset, modY → resonance offset), finePitch adds cents. **Slide semantics (FL):** a slide note does not trigger a new voice; for every voice of the same channel and same color group sounding at the slide note's start, the pitch glides from its current pitch to the slide note's pitch linearly in semitones over the slide note's length, then stays (a slide note also carries velocity: ignored; pan/mod: glide too); several slide notes chain. **Portamento:** a porta note triggers normally but its pitch starts at the previous note's pitch (same channel and color, most recent note-on) and glides to its own over the channel's slide time (plan 16 `slideMs`, default if 0: 50 ms). Slide/porta pitch glides are sample-accurate, block-size independent, and stack with root/fine/PITCH knob/automation/INS pitch env/arp (plan 18 NoteFx passes the properties through: echoes copy pan/mod/fine; slide notes are not arpeggiated or echoed). App: NoteModel gains the fields; `.musian` notes store them only when non-default (old files → defaults); property lane selector (Velocity, Pan, Fine pitch, Release, Mod X, Mod Y) using the existing velocity lane widget generalised; Shift+drag sets a range, Alt+click resets, Alt+wheel adjusts; double-click on a note opens a small desktop-style properties panel (PAN, VEL, REL, MODX, MODY, Fine, Slide, Porta, Color group, Start, Length) with knobs; slide notes drawn with a triangle marker, porta with a small arrow; color group shown as note tint (16 colors from the palette, both themes); new tools Slide (S) and Porta (O) toggles in the tool strip that make newly drawn notes slide/porta; plan 19 tools preserve the properties (duplicate/chop/glue/flam copy them; glue keeps the first note's).

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §8.3, §8.4.

## Global Constraints

- Defaults reproduce today's output bit-identically (golden renders, sampler and synth).
- Old C API `musian_set_channel_notes(_in)` keeps working (notes get default properties).
- Fine pitch range ±100 cents; release mapping 0..1 → ×0.25..×4 (0.5 = ×1) exponential; pan/mod offsets additive then clamped.
- Slide notes never start voices; a slide with no sounding voice in its color group is silent (FL behaviour).
- Export == realtime render (block-size independent); no allocation/locks/I/O on the audio thread; MSVC /W4 /WX clean.
- Every edit undoable (lane drags one step per gesture; panel knobs one step per gesture), `.musian` round trip, old files → defaults.
- Desktop look only (no Material dialogs/menus beyond existing MenuAnchor style), both themes, Portuguese labels/hints; no GUI automation; never push unless asked.

## Review Focus

1. 808 slide: a long bass note + a slide note overlapping its tail glides exactly over the overlap and ends on the slide pitch; two color groups slide independently.
2. Slide note on a channel in mono/porta mode (plan 16) and with cut groups: no double glide, no retrigger.
3. Porta note as the first note of a pattern (no previous note) plays at its own pitch with no glide; after a loop wrap it glides from the last note of the previous loop.
4. Release property with volume envelope off (sampler, plan 17 off): has no effect (documented) — no crash, no change in sound.
5. Chop/glue/duplicate/copy-paste/quantize keep properties; slide notes excluded from arpeggiate/strum tool expansions (plan 19) — or document if included.

---

### Task 1: Engine note properties, slide and portamento

**Files:** modify `engine/src/core/sampler.{h,cpp}`, synth engine, `engine/src/core/note_fx.{h,cpp}`, `engine/src/engine.{h,cpp}`, C API header + impl; tests `engine/tests/note_props_test.cpp` (unique temp folders).

- [ ] Step 1 (RED): golden defaults; old API = defaults; each property's effect (pan, release scaling with env on/off, modX/modY on sampler filter + synth filter, fine pitch cents exact); slide glide exact over overlap, chained slides, color groups independent, slide with no voice silent, slide not triggering; porta from previous note, first-note no glide, across loop wrap; mono/porta channel + slide; NoteFx echoes copy properties, slide notes bypass arp/echo; export == realtime odd block sizes; C API struct version/size validation.
- [ ] Steps 2–4: implement → GREEN (`cmake --build build/engine-win && ctest --test-dir build/engine-win -j8`; SynthPerf.SixteenHighVoicesAdditive is known timing-flaky under -j8). Step 5: commit `feat(engine): per-note properties, slide and portamento`.

### Task 2: App note properties

**Files:** modify `app/lib/state/notes.dart`, `app/lib/state/note_tools.dart` (preserve properties), document/replay, engine bindings + FakeEngine, `app/lib/ui/piano_roll/{velocity_lane,note_grid,tool_strip,piano_roll}.dart`; create `app/lib/ui/piano_roll/note_props_panel.dart`. Tests `app/test/note_props_test.dart`.

- [ ] Step 1 (RED, FakeEngine): lane selector switches property; drag/Shift-range/Alt-reset/Alt-wheel per property, one undo per gesture; double-click opens the panel, knobs edit one undo per gesture; Slide/Porta tools mark new notes; markers and color tint render; note tools preserve properties; document round trip; old document → defaults; engine receives properties via the new API.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, rebuild engine then `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): per-note properties, slide and porta`.
