# FW-011: Win32 beyond initial

- **Status:** Planned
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

## Follow-ups

- None yet.
