# Musian 07 — .musian project file Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Save and open whole projects as one portable `.musian` file (like FL's zipped project): Playlist tracks/clips, Channel Rack channels/steps/notes, Mixer, BPM/swing/pattern length/modes and every sample used, so the project opens identically on another computer.

**Architecture:** A `.musian` file is a ZIP with `project.json` (schema version 1) and `samples/<sha1-8>_<name>.<ext>` (each distinct source file stored once). Dart builds a `ProjectDocument` from the providers (pure data, `toJson/fromJson`), writes the zip on a background isolate, and on open extracts samples to a per-project cache folder, resets the engine and replays the document through the existing EngineApi calls (addTrack/loadClip/region/gain/mute/route, addChannel/steps/notes/route, mixer setters, BPM…). No engine changes.

**Tech Stack:** Flutter 3.50.3 Windows, Riverpod 3, `archive` (pure Dart ZIP), `crypto` (sha1), `path_provider` (cache dir); existing file_picker for save/open dialogs.

**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md (§2, §7 — project file). User request: "salvar a música como um arquivo próprio do musian, para quando jogar em outro computador, conseguir abrir o mesmo arquivo com tudo lá" (samples, Piano Roll notes, EQ, the whole track).

## Global Constraints

- Desktop look only: no Material dialogs/snackbars; the unsaved-changes prompt is a small desktop-styled modal (`MusianDialog` in `app/lib/ui/controls/`) with "Salvar", "Não salvar", "Cancelar"; status via `hintProvider` in Portuguese.
- Extension `.musian`; window title `Musian — <nome>` with a leading `•` when there are unsaved changes ("dirty" = any history change or setting change since last save/open).
- Menu Arquivo (FL order): Novo (Ctrl+N), Abrir… (Ctrl+O), Salvar (Ctrl+S), Salvar como… (Ctrl+Shift+S), separator, Importar áudio… (moves to Ctrl+I; FL uses Ctrl+O for open), separator, recent files (max 5, stored in settings).
- Schema: `{"format":"musian","version":1,"bpm","swing","patternLength","songMode","metronome","masterVolume","stretch","tracks":[{id,name,colorIndex,volume,pan,mute,solo,insert,clips:[{sample,start,offset,length,gain,muted,originalBpm}]}],"channels":[{id,name,sample,volume,pan,mute,solo,insert,steps:[bool],notes:[{start,length,pitch,velocity,muted}],originalBpm}],"mixer":[{index,name,volume,pan,mute,solo,stereoSep,phase,swap,eq:[{freq,gain}x3]}],"samples":{"<key>":"samples/<file>"}}`. Unknown fields ignored; `version` > 1 → refuse with hint "Arquivo de uma versão mais nova do Musian".
- Sample identity: SHA-1 of file bytes (first 8 hex chars + original name); same file used by many clips/channels stored once.
- Opening never mutates the current project until the whole document parsed and all samples extracted; on any failure the current project stays as it was and a hint explains ("Não foi possível abrir este projeto").
- Saving is atomic: write `<name>.musian.tmp` then rename over the target.
- Never push unless the user asks.

## Review Focus

1. Round trip: save → new → open produces engine calls equivalent to the original state (same regions, gains, mutes, steps, notes, routes, mixer, BPM), including clips that were trimmed/sliced and channels restored after delete.
2. Missing sample file at save time (moved/deleted after import) → save still succeeds, that item is skipped with a hint listing the missing names.
3. Corrupt/truncated zip or JSON → current project untouched, hint shown.
4. Two different files with the same name → stored separately (hash in name).
5. Unsaved changes + Novo/Abrir/close window → prompt; Cancelar keeps everything.

---

### Task 1: Project document model + zip writer/reader

**Files:** Create `app/lib/project/{document.dart,musian_file.dart}`; add deps `archive`, `crypto`, `path_provider` to `app/pubspec.yaml`. Test `app/test/project_document_test.dart`.

**Interfaces:** `class ProjectDocument` (+ nested `TrackDoc, ClipDoc, ChannelDoc, NoteDoc, InsertDoc`) with `toJson()` / `static ProjectDocument fromJson(Map)` (throws `FormatException` on bad shape, `UnsupportedProjectVersion` on version > 1). `ProjectDocument captureDocument(Ref|WidgetRef ref)` reads projectProvider, channelRackProvider, mixerProvider, settings. `Future<SaveResult> writeMusianFile(String path, ProjectDocument doc)` (collects samples by SHA-1, zips, atomic rename; `SaveResult.missing` lists skipped names). `Future<LoadedProject> readMusianFile(String path, {required Directory cacheRoot})` (extracts to `cacheRoot/<sha1 of file path+mtime>/samples/`, returns doc + absolute sample paths).

- [ ] Step 1: tests — JSON round trip equality for a document with 2 tracks (trimmed clip, muted clip), 2 channels (steps, 3 notes, insert 4), mixer with EQ changes; version 2 → UnsupportedProjectVersion; missing `format` → FormatException; write+read zip in a temp dir restores the same document and the sample bytes; two different `kick.wav` files stored as two entries; same file used twice stored once; missing source file → SaveResult.missing == ['gone.wav'] and save succeeds; truncated zip → throws, no partial files left outside the temp extract dir; `.tmp` file is gone after save.
- [ ] Step 2–4: FAIL → implement → PASS (analyze clean). Step 5: commit `feat(app): .musian project document and zip format`.

### Task 2: Save/Open/New flows, dirty state, menu

**Files:** Create `app/lib/state/project_file.dart` (`projectFileProvider`: path, name, dirty; `newProject()`, `open(path)`, `save()`, `saveAs()`; recent files), `app/lib/ui/controls/musian_dialog.dart`; modify `app/lib/state/{project_state,channel_rack,mixer,history}.dart` (a `reset()` on each and a `loadFrom(doc, samplePaths)` replay that drives the engine; history marks dirty and clears on load), `app/lib/ui/shell/menu_bar.dart`, `app/lib/ui/shell/desktop_shell.dart` (shortcuts; close button intercepted via `AppLifecycleListener.onExitRequested`), `app/lib/engine/*` if a `resetProject()` engine call is needed (it may remove all tracks/channels via existing calls instead — prefer existing calls), `app/windows/runner/` (tiny MethodChannel `musian/window` with `setTitle`, since Flutter has no built-in desktop title API). Test `app/test/project_file_test.dart`.

- [ ] Step 1: tests (FakeEngine) — Ctrl+S on an untitled project opens the save picker (fake), writes the file, title becomes "Musian — beat" without `•`; any edit sets `•`; Ctrl+Z back to the saved point still shows `•` (FL behaviour: any change marks dirty) ; Novo with unsaved changes shows the prompt, Cancelar keeps state, Não salvar resets (engine has no tracks/channels, BPM 120, mixer defaults); Abrir replays: engine receives addTrack/loadClip/setClipRegion/setClipGain/setClipMute/routeTrack, addChannel/setStep/setChannelNotes/routeChannel, setInsert*/setInsertEq, setBpm/setSwing/setPatternLength/setSongMode/setMetronome/setMasterVolume/setStretchEnabled with the document values; opening a corrupt file leaves the project and engine untouched and shows the hint; recent list keeps 5, newest first; Importar áudio is Ctrl+I.
- [ ] Step 2–4: FAIL → implement → PASS (analyze clean; `flutter build windows --debug`). Step 5: commit `feat(app): save and open .musian projects`.

### Task 3: Manual round trip

- [ ] Build, make a project (tone channel with notes + steps, a playlist clip trimmed, mixer routing + EQ), save to the scratchpad, Novo, Abrir, screenshot both before/after in Lab White; copy the `.musian` to another folder after deleting the original WAVs and open again (portability). Fix anything found. Commit `fix(app): project file polish` if needed.
