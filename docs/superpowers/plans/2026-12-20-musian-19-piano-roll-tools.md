# Musian 19 — Piano Roll tools, scales, chords and ghost notes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FL's Piano Roll musical helpers (guide §8.2, §8.5, §8.6): the **Tools menu** (Quantize, Chop, Glue, Articulate/legato, Strum, Arpeggiate, Flam, Claw machine, Limit, Flip, Randomize, Scale levels, LFO), **Snap to scale**, **Chord Stamp**, **Ghost notes** (Alt+V) and the missing basic actions (↑/↓ semitone, Ctrl+↑/↓ octave, Ctrl+B duplicate, Ctrl+C/V copy/paste, Ctrl+A select all, Ctrl+drag box select), each tool applying to the selection (or all notes when nothing is selected) as one undo step.

**Architecture:** App-only (no engine change: tools edit the pattern's notes, which already publish to the engine). Task 1 builds a pure, framework-free Dart library `app/lib/state/note_tools.dart` of deterministic functions `List<NoteModel> f(List<NoteModel> notes, Set<int> selectedIds, Params p, {required int ppq /*96*/, required int stepTicks /*24*/})` returning the new note list (new notes get fresh ids from a passed id allocator; ids never reused). Randomize/Claw/Chop "random" use a seeded `Random(seed)` with the seed shown in the dialog (re-roll button) so results are reproducible. `music_theory.dart`: scales (major, natural minor, harmonic minor, melodic minor, dorian, phrygian, lydian, mixolydian, locrian, major/minor pentatonic, blues, chromatic) × 12 roots; chords (major, minor, dim, aug, sus2, sus4, 6, m6, 7, maj7, m7, dim7, m7b5, 9, maj9, m9, add9, 11, 13 + inversions 0..3). Task 2 wires UI: a "Ferramentas" (Tools) menu in the Piano Roll header + shortcuts (Alt+Q quantize dialog, Ctrl+Q quick quantize, Alt+U chop, Ctrl+U quick chop, Ctrl+G glue, Alt+L articulate, Ctrl+L quick legato, Alt+S strum, Alt+A arpeggiate, Alt+F flam, Alt+W claw, Alt+K limit, Alt+Y flip, Alt+R randomize, Alt+X scale levels, Alt+O LFO); each dialog is a small desktop-style floating Musian window (not a Material dialog) with live preview (changes shown while open, Aceitar commits one undo step, Cancelar/Esc reverts); Snap-to-scale toggle + root/scale pickers in the Piano Roll toolbar (new/moved notes snap to the scale; keyboard rows out of scale shaded); Chord Stamp picker (chord + inversion; draw tool places the whole chord); Ghost notes toggle (Alt+V) drawing other channels' notes of the same pattern as solid faint blocks and notes from overlapping patterns in the Playlist at the current position as outlines (read-only, not clickable).

**Tool definitions (exact):**
- Quantize: start strength 0..100% and length strength 0..100% toward the grid (snap value from the toolbar); optional "só início".
- Chop: into pieces of N grid steps (or pattern "1/2, 1/4, 1/8, 1/16, triplets"); pieces keep pitch/velocity.
- Glue: merge selected notes of the same pitch that touch or overlap into one.
- Articulate: set length to legato (until next note start of the same channel), or a fixed fraction 10..200% of current length, or staccato (25%).
- Strum: offset each chord member (notes sharing a start) by time 0..1 step × index, direction up/down/alternate, with velocity curve −1..1.
- Arpeggiate: notes sharing a start become a sequence at a rate (1/32..1/2 bar), pattern up/down/up-down/random, gate 10..100%, range 1..4 octaves, over the chord's length.
- Flam: add a copy before each note at offset 1..48 ticks with velocity ×0.1..1.
- Claw machine: remove every Nth slice of length L (grid steps) and close the gap (shift following notes left).
- Limit: fold pitches into a range [low, high] by octaves; optional "na escala" snaps to the current scale.
- Flip: horizontal (mirror time within the selection's span) or vertical (mirror pitch around the selection's center or a chosen pivot).
- Randomize: generate notes in the selection's time span (or 1 bar) with density 0..100%, pitch range, scale-restricted option, length range, velocity range; or vary existing notes' velocity/start ±.
- Scale levels: velocity v' = clamp(center + (v − center) × factor), factor 0..2, center 0..1; and offset −1..1.
- LFO: write velocity as a waveform (sine, triangle, square, saw) across the selection: period in steps, amount, offset, phase.

**Tech Stack:** Flutter 3.50.3 Windows, Riverpod 3, Dart.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md §8.

## Global Constraints

- Ticks at PPQ 96, step = 24 ticks; every tool result has length ≥ 1 tick, pitch 0..127, velocity 0..1, start ≥ 0; muted state preserved.
- Each tool application (and each shortcut action) is exactly one undo step; Cancelar leaves history untouched.
- Deterministic: same input + params + seed → same output (unit-tested).
- Ghost notes never edit, never receive pointer events.
- Desktop look only (no Material dialogs/snackbars/ripples; menus like existing MenuAnchor use are fine), both themes, Portuguese labels and hints; no GUI automation; never push unless asked.
- Note: per-note properties (pan, mod X/Y, fine pitch, release, slide, porta, color groups) are NOT in this plan (they need engine work) — the next plan.

## Review Focus

1. Tools on an empty selection apply to all notes; on an empty pattern do nothing and record no undo step.
2. Glue/legato with overlapping chords of different pitches never merges across pitches.
3. Arpeggiate/strum on notes near the pattern end don't produce notes past the pattern length unless the pattern auto-extends as drawing does today (match existing behaviour).
4. Live preview + Cancelar after the pattern was changed elsewhere (e.g. undo while the dialog is open) restores consistently (dialog closes on external change).
5. Snap to scale + Ctrl+↑/↓ (octave) keeps notes in scale; ↑/↓ steps to the next in-scale pitch when snap is on.

---

### Task 1: note_tools and music_theory libraries

**Files:** create `app/lib/state/note_tools.dart`, `app/lib/state/music_theory.dart`; tests `app/test/note_tools_test.dart`, `app/test/music_theory_test.dart`.

- [ ] Step 1 (RED): one test group per tool with exact expected note lists (incl. edge cases from Review Focus 1–3 and the Global Constraints clamps), determinism with seeds, scale membership/next-in-scale for all scales × roots, chord intervals and inversions.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`). Step 5: commit `feat(app): piano roll note tools and music theory`.

### Task 2: Piano Roll Tools menu, dialogs, scale snap, chord stamp, ghost notes, actions

**Files:** create `app/lib/ui/piano_roll/tools_menu.dart`, `app/lib/ui/piano_roll/tool_dialogs.dart`, `app/lib/ui/piano_roll/ghost_layer.dart`; modify piano_roll.dart, note_grid.dart, keyboard.dart, piano_roll_view.dart (scale/chord/ghost state, saved per project in `.musian` view settings if a view section exists, else session-only — document), notes.dart/history (one-step commands). Tests `app/test/piano_roll_tools_test.dart`.

- [ ] Step 1 (RED): every menu item + shortcut opens its dialog or applies its quick action; live preview + Aceitar = one undo step; Cancelar/Esc reverts with no history entry; external change closes the dialog; snap-to-scale on drawing/moving/↑↓/Ctrl+↑↓; out-of-scale keyboard rows shaded; chord stamp draws the chord; ghost notes render other channels/overlapping patterns and ignore pointer events; Ctrl+B/C/V/A, arrows, Ctrl+drag box select.
- [ ] Steps 2–4: implement → GREEN (`flutter analyze`, full `flutter test`, `flutter build windows --debug`; don't commit generated_plugins.cmake). Step 5: commit `feat(app): piano roll tools menu, scales, chord stamp and ghost notes`.
