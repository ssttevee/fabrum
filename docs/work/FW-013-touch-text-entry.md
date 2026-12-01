# FW-013: Inline text entry on touch devices

- **Status:** Planned
- **Depends on:** FW-005, FW-006
- **Branch:** `fw/013-touch-text-entry`

## Goal

Edit drawn text inline on touch devices, and handle the safe area and the on-screen keyboard.

## Scope

- A hidden `<textarea>` mirror (or `EditContext`) for drawn text editors on the web.
- `ui.safeArea()` from `env(safe-area-inset-*)`.
- Follow `visualViewport`: resize the viewport when the keyboard shows, and scroll the focused element into view.
- Keep `ctx.systemText` for hosts with no inline path.
- Document it in `docs/app.md`.

## Acceptance criteria

- Playwright tests with a touch device profile.
- A manual check on iOS Safari and Android Chrome (recorded in the log).

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
