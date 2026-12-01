# FW-011: Win32 beyond initial

- **Status:** Merged
- **Depends on:** FW-001
- **Branch:** `fw/011-win32-parity`

## Goal

Bring Win32 to parity with AppKit and GTK: per-monitor DPI, IME and the widget set.

## Scope

- A parity table of widget kinds and services for AppKit, GTK, Win32 and web in `docs/platforms.md`.
- The missing widget kinds on Win32.
- Per-monitor DPI v2: `WM_DPICHANGED` relayout of native controls, canvas scale and fonts.
- Real installed IME checks (Japanese and Pinyin) and multi-monitor DPI checks wait for a Windows machine (Q2). Prepare a checklist for them.
- Windows CI runs the headless tests and as many desktop tests as the runner allows.

## Acceptance criteria

- The parity table has no gap for the common widget set.
- Cross-compile and CI are green. Real-IME and DPI checks are recorded, or listed as open with the reason.

## Log

- 2026-12-01: Planned.
- 2026-12-01: A Codex design child reviewed the code. It found that all
  common kinds already had a native Win32 creation path. The gaps were the
  look of the switch, search and spinner kinds.
- 2026-12-01: CI input from the first run (`windows-desktop`, not required).
  The services test failed with `CreateDirectoryFailed`. It made its directory
  under a relative `.zig-cache`, which does not exist on the runner (the cache
  is in `.tools/zig-cache`). The test now uses `GetTempPathW`, and the leak on
  that error path is gone. The `canvas begin failed` and `canvas presentation
  failed` lines come from the rendering test. It injects device loss and create
  failures on purpose. The test prints PASS. These lines are expected noise,
  not a runner limit and not a renderer bug. Passed on the runner:
  single-window, text, rendering, capture, scrolling and drawn-scroll.
  The services failure stopped the other steps of the chain, so they did not
  run: overlay, close, controls, theme and metrics. They need a new run.
- 2026-12-01: Widgets. A switch is now a push-like checkbox with On/Off or its
  title. A search field has a clear button (a child `BUTTON` of the `EDIT`).
  A spinner is a `STATIC` window drawn by a timer (twelve dots). The parity
  table is in `docs/platforms.md`.
- 2026-12-01: DPI. The code review found a real bug. `WM_DPICHANGED` updated
  the fonts, but it did not move the native controls. Native frames are in
  points, and the runtime sets them only when they change, so the controls kept
  their old pixel frames until a layout change. The handler now repositions
  every control, updates scroll ranges and fits the layers. The manifest was
  correct (PerMonitorV2). Added `automation().injectDpi` and a test in
  `test/native_win32_widgets.zig`: it scales the frame, font and spinner by 1.5
  and back.
- 2026-12-01: IME. The drawn editor had no answer to `IMR_QUERYCHARPOSITION`,
  which modern input methods use to place the candidate window. It answers now,
  and the text test checks the answer against the caret position. No
  `ImmAssociateContext` call is needed: the canvas windows keep the default
  context. Reconversion and TSF text stores remain open.
- 2026-12-01: Rich text in Direct2D. I read `renderRich`, `layout()`
  (`CreateTextFormat` with the italic style) and the measure and ascent code. I
  found no clear bug. It matches the Cairo path. I added a test that draws a
  fragment, a background and a decoration. It has not run on Windows.
- 2026-12-01: Code review (Codex child). Two findings, both fixed. (1) Focus
  went to the clear button of a search field, because `focusHwnd` used the
  first part of every compound control. (2) The clear button could go stale
  after an IME commit or `EM_REPLACESEL`. It now updates on `EN_CHANGE`. The
  review found nothing in the switch, spinner, DPI, `IMR_QUERYCHARPOSITION`
  and test code. No finding was rejected.
- 2026-12-01: Checks run here: `zig build build-win32-*` for every step with
  `-Dtarget=x86_64-windows` (all compile), and `zig build test` on the host.
  The new desktop test and the Direct2D test have not run: no Windows machine.
- 2026-12-01: Merged into `trunk` (a conflict in `README.md` only). Orchestrator decision: the push-like toggle is the switch for now, because it is a native control. A sliding owner-drawn switch stays a follow-up. The manual checklist waits for the user's Windows machine.

## Follow-ups

- Run the Win32 manual checklist in `docs/platforms.md` on a Windows machine.
- A sliding owner-drawn switch. Today it is a toggle button.
- IME reconversion (`IMR_RECONVERTSTRING`) and a TSF text store.
- Localized "On" and "Off" text for an untitled switch.
- The services and dialogs read `GetDpiForWindow` directly, so
  `injectDpi` does not cover them.
- Move desktop steps into the required CI set after the next green run (see the
  reply of this work item).
