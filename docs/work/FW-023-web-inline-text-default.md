# FW-023: Inline text by default and safe area in the web examples

- **Status:** Planned
- **Depends on:** FW-013
- **Branch:** `fw/023-web-inline-text-default`

## Goal

Give drawn text editors an input method in desktop browsers too, and make the web examples respect the safe area.

## Scope

- Turn inline text entry (`web/input.js`, FW-013) on by default in all browsers, not only with a coarse pointer. Drawn editors on AppKit, GTK and Win32 have an input method, so the web on the desktop must match. Keep `start(..., { inlineText: false })` to turn it off.
- Check that a desktop browser with a physical keyboard still gives the same keys, shortcuts, focus and Tab behavior to drawn editors (the mirror must not steal Tab or shortcuts, and the drawn caret blink and selection must stay right).
- Pad the web examples by `ui.safeArea()` where content can sit under a notch or the home indicator.
- Update the browser tests and `docs/platforms.md`.

## Acceptance criteria

- A drawn editor in Chromium, Firefox and WebKit on the desktop takes an IME composition (CDP in Chromium, simulated composition events in the others).
- `zig build test-web` passes in the three engines.

## Log

- 2026-12-01: Planned, from the FW-013 questions. Orchestrator decision: inline text on by default; the examples pad by the safe area.

## Follow-ups

- None yet.
