# Musian 29 — Menus and Settings Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Tech Stack:** C++20 engine, dart:ffi, Flutter 3.50.3 Windows, Riverpod 3.
**Spec:** docs/superpowers/specs/2026-12-17-musian-desktop-design.md; docs/reference/FL_Studio_2026_guia_completo.md

**Goal:** Complete menus (guide §5.1) and the Settings window (F10, guide §22), including choosing the audio output, buffer and sample rate.

**Architecture:** `app/lib/ui/settings/` holds one in-app glass window (WindowKind.settings) with tabs; each tab is its own file and registers in one list, so plan 30 adds "MIDI" with one line. Values go through typed accessors over `appSettingsProvider`; the existing `settings.dart` values move there once, keeping what the user had. The engine gains device enumeration and options.

Decisions:
- **Áudio:** output device (or "Padrão do Windows", which follows the system default), mode Compartilhado / Baixa latência (IAudioClient3) / Exclusivo, buffer in the sizes the device offers, sample rate, measured latency in ms and the state of the device, "Testar som". ASIO is out of scope (needs a licensed SDK): the tab does not mention it. API: `musian_output_device_count/info`, `musian_set_output(e, id_or_null, mode, buffer_frames)`, `musian_output_info`. A refused combination keeps the previous device running and says why. A device that disappears is replaced by the default and comes back when it returns.
- **Sample rate:** if the engine cannot change rate while alive, the change applies at the next start and the tab says so. Never resample the open project's saved data because of it.
- **Geral:** theme, glass intensity, interface scale (80–150 %), animations on/off, undo levels (20–1000), start with (projeto vazio / último projeto / modelo), hints on/off.
- **Arquivos:** folders for takes, projects and presets (with "Restaurar padrão"), extra Browser folders (same list as the Browser), automatic copies on/off, interval (1–30 min), how many (3–50). Pruning keeps the safety rules of autosave.dart.
- **Projeto** (saved in the project, undoable): título, autor, gênero, comentários, BPM, compasso, pan law (Circular as today, Triangular); **F11** opens this tab. The pan law default must be today's sound.
- **Menus:** Arquivo + "Salvar nova versão" (name_2, _3… never overwriting) and "Abrir pasta do projeto"; Editar (Desfazer/Refazer with the step's name, Recortar, Copiar, Colar, Duplicar, Apagar, Selecionar tudo, Histórico), acting on the focused window and disabled when it cannot; Adicionar + efeitos (selected insert), camada, automação of the last touched knob; Patterns + próximo vazio, dividir por canal, mover para cima/baixo, cor; Ver + every window, "Fechar todas as janelas" (F12), "Organizar janelas", layouts; Opções opens the tabs plus the toggles of today; Ferramentas (editor de áudio, limpar samples sem uso, medir latência if it exists); Ajuda (Atalhos do teclado: searchable list generated from one shortcut table; Pasta de dados; Sobre o Musian with version).
- One shortcut table `app/lib/state/shortcuts.dart` (id, label, activator, section) feeds desktop_shell, the menus and the Ajuda list. Existing keys do not change in this plan (Ctrl+N stays "Novo"; plan 33 decides with the user).

## Global Constraints

- Projects saved before this plan load and sound exactly as before (golden renders bit-identical when no new feature is used). Unknown or missing optional fields fall back to defaults. Do NOT bump the document format version (3): the integration step decides once for the whole wave.
- Audio thread: no allocation, locks or I/O; lock-free snapshots and SPSC queues as today. Export == realtime, independent of block size and of what played before; beginExport/endExport must cover any new state.
- Every project edit is one undo step (also when a drag is interrupted), marks the project dirty, and survives save, autosave, recovery and templates. Program settings live in app_settings.dart, never in the project or its undo.
- Never use the names Image-Line, Fruity, FPC, Maximus, Xfer, Roland or other product names. Desktop look only (no Material dialogs, snackbars, tooltips with ripples); Lab White and Smoke themes; flat circular knobs (VOL yellow, PITCH purple, SWING orange, others purple); Portuguese labels and hints.
- MSVC /W4 /WX clean. No GUI automation. Never push. Do not commit generated plugin files.
- Three branches run in parallel (29 settings, 30 midi, 31 visualizers): keep edits to shared files minimal and additive. Owners: 29 menu_bar.dart, settings and the device code; 30 recording.dart and live notes; 31 toolbar.dart's visor and meters. Reserved: automation kinds 25-29 for plan 30; effect id 17 for plan 31.
- Scratch files only in your own scratchpad subfolder, absolute paths, private TMP/TEMP for tests. The disk is almost full (about 15 GB free): one build folder per compiler, delete exports and temp files when done.
- Slow suites: split into independent parts run at the same time, without skipping any test.

## Review Focus

1. Changing device, mode or buffer while playing, recording, exporting or previewing: no crash, no lost take, no stuck note.
2. Unplugging the device in use, or no device at all: the app keeps working and recovers.
3. Settings from an older version, damaged or read-only: defaults, nothing destroyed.
4. "Limpar samples sem uso" with samples needed by undo, pads, automation or another window: never loses audio, never deletes the user's files.
5. Editar commands with a text field focused act on the text, not on clips or notes.

### Task 1: Engine output device

**Files:** modify engine/src/platform/{audio_device.h,wasapi_device.cpp}, engine.{h,cpp}, engine_c_api.cpp, musian_engine.h, app/lib/engine/*; create engine/tests/output_device_test.cpp (fake device behind the existing factory).

- [ ] RED: list, choose, refuse and keep the old one, lost and returned device, change while playing/recording/exporting, buffer and latency reported.
- [ ] GREEN (full ctest, MSVC). Commit `feat(engine): choose the audio output`.

### Task 2: Settings window

**Files:** create app/lib/ui/settings/{settings_window,audio_tab,general_tab,files_tab,project_tab}.dart; modify settings.dart, autosave.dart, history.dart, document.dart, window manager; test app/test/settings_window_test.dart.

- [ ] RED then implement in small commits `feat(app): …`: every value is applied at once, remembered, and restored on start; migration of today's settings; keyboard and Esc.

### Task 3: Menus

**Files:** create app/lib/state/{shortcuts,edit_commands}.dart, app/lib/ui/shell/{about_panel,shortcuts_panel}.dart; modify menu_bar.dart, desktop_shell.dart; test app/test/menus_test.dart.

- [ ] RED then implement. Every entry does something or is disabled with a reason in the hint; the shortcut shown is the one that works.
- [ ] GREEN (`flutter build windows --debug`, `flutter analyze`, full `flutter test`).
