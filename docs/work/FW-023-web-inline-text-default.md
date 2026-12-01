# FW-023: Inline text by default and safe area in the web examples

- **Status:** Merged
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
- 2026-12-01: A Codex child gave a plan. The main risk was Tab in the mirror.
- 2026-12-01: `start()` now makes the mirror in every browser (`inlineText: false` turns it off).
- 2026-12-01: Tab in the mirror cycled inside the app and never left it. Now `fabrum.js` lets Tab and Shift+Tab go on in the page at the ends of the chain (`Runtime.focusWraps`), as for a DOM control. Shift+Tab uses the same `tabIndex` trick, so it does not meet the host first. New `InlineText.owns`.
- 2026-12-01: Checked on the desktop in three engines: typed text, arrow keys, Home, End, Shift selections, select all, undo, click and drag in the drawn editor (the mirror keeps the focus and does not take the pointer), Enter, Escape, copy, cut and paste, and focus that leaves for the page. Only Tab needed a change.
- 2026-12-01: New `test/web/desktop_text_test.mjs` (`zig build test-web-desktop`, part of `test-web`): composition by `Input.imeSetComposition` in Chromium and by events in the other engines. Copy and paste run only in Chromium: the page clipboard needs a permission in the other two.
- 2026-12-01: Fetch, Form, Services, Long list and Transcript pad by `ui.safeArea()`. Counter and Grid export a shared component and are not changed.
- 2026-12-01: Docs updated (`platforms.md`, `app.md`, `development.md`).
- 2026-12-01: Review by a Codex child. One finding: an Alt+letter shortcut never reached the module while the mirror had focus. Fixed in part: `mirrorOwnsKey` now gives Alt plus a letter or digit to the module when the key value stays the plain letter (Windows, Linux). Option on a Mac makes another character, so the mirror keeps it as text. A full fix needs the shortcut list of the module in JS.
- 2026-12-01: Tests: `zig build test`, `zig build test-web-node`, `zig build test-web` pass in Chromium, Firefox and WebKit.
- 2026-12-01: Merged into `trunk` (a conflict in the Tab handling of `fabrum.js`; the orchestrator kept the FW-014 code, which covers the mirror too). All checks pass, with the new desktop text tests in three engines. Orchestrator answers: a press on empty drawn space keeps the drawn focus for now (follow-up, all platforms); Tab without the mirror already leaves at the chain ends (FW-014).

## Follow-ups

- A press on empty drawn space does not clear the drawn focus, so the mirror stays. The runtime does this with and without the mirror. Decide if it must change.
- Tab in a drawn element without the mirror (inline text off) still keeps the keyboard in the host. Make it leave at the chain ends too, with the accessibility work.
- After Tab leaves at the end and Shift+Tab comes back, the focus moves one element from the old one, not to the last one. The same happens for DOM controls.
