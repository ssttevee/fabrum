# FW-013: Inline text entry on touch devices

- **Status:** Merged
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

## Decisions

- **Mirror, not `EditContext`.** A `<textarea>` works in iOS Safari (no
  `EditContext` there), gives autocorrect the real text around the caret and
  is easy to test. `EditContext` can be a later adapter.
- **The module is the source of truth.** The page copies the editor's text and
  selection into the mirror after each frame. The user's edit is a request.
  The page does not write to the mirror while the browser composes.
- **Edits are diffs.** An `input` event compares the mirror text before and after
  and sends `commit` (typing at the caret) or `replace`. A composition sends
  `preedit` and one `commit` at `compositionend`. The page tracks the expected text
  after a commit, so any order of the last `input` and `compositionend` events works.
- **Keys.** The mirror owns printable keys, Backspace and Delete. The module
  gets the other keys through `Runtime.key`.
- **Boundary.** New exports `fabrum_text_client`, `fabrum_text_edit` and
  `fabrum_safe_area`, and a new start flag. The old ABI does not change. A module
  without the exports keeps the modal `systemText` path.
- **`Capabilities.inline_text`** is a new field. It is separate from `keyboard`, so
  a host says "I edit in place" without changing what the keyboard is.
- **Safe area** lives in the runtime core (`Ui.safeArea`, `Runtime.setSafeArea`),
  not in `Capabilities`, because the insets change at rotation.
- **Keyboard: resize, not an inset.** The page gives the host the visible height.
  Views need no new API, and fixed bars and scroll views work. The module
  scrolls the focused element into view after the new layout
  (`Runtime.revealFocus`). With `interactive-widget=resizes-content`
  the browser does the resize and the page takes nothing off twice.
- **Focus in the tap.** The `pointerup` handler runs the module's frame
  (`Fabrum.flush`) and focuses the mirror in the same gesture, for iOS. The `pointerdown`
  handler does not move focus to the host while the mirror has it, so the
  keyboard does not flash.
- **Long press** selects the word under the finger (a double click's selection).
  Selection handles are a follow-up.

## Log

- 2026-12-01: Planned.
- 2026-12-01: Asked a Codex child for a design plan, and followed it. Changes:
  - Zig: `TextGeometry.InputClient`, `Runtime.textClient`, `Runtime.setSafeArea`,
    `Runtime.revealFocus`, `Ui.safeArea`, `Capabilities.inline_text`, a long press
    that selects a word, and the web exports.
  - JS: new `web/input.js` (`InlineText`, `watchViewport`); small hooks in `fabrum.js`
    (`textEdit`, `setSafeArea`, `flush`, the sync after a frame, the focus in `pointerdown`
    and `pointerup`).
  - A `phone` example (`examples/phone_web.zig`, `examples/web/phone.html`).
  - Docs: `docs/app.md` (Text editing, Safe area), `docs/platforms.md` (Text entry on touch
    devices, Safe area and the on-screen keyboard, the ABI tables, the manual checklist, tests).
- 2026-12-01: A bug found by the Playwright test: `fabrum_text_edit` checked the range against
  the text of the last frame. A fast Backspace after typing was dropped. The check is gone,
  because the editor clamps offsets itself.
- 2026-12-01: Results (macOS, Zig 0.17.0):
  - `zig build test`: pass (new tests in `src/app/input_test.zig`).
  - `zig build test-web-node`: pass (13 new tests in `test/web/input_test.mjs`).
  - `zig build test-web` (Chromium, Firefox, WebKit): pass. The new touch tests run in
    Chromium (Pixel 7) and WebKit (iPhone 15): 8 and 7 tests, with a real input method
    composition by CDP in Chromium. Headless Chromium fired `requestAnimationFrame` on this
    Mac today, so no engine was left out.
  - Playwright browsers: `.tools/web-test/browsers` links to the browsers of another worktree.
- 2026-12-01: Code review by a Codex child. Findings and decisions:
  - A composition could commit into another editor if the user tapped a second
    editor during the composition. Fixed: the page ends the composition (a
    cleared pre-edit, no commit) before it shows the other editor. A Node test covers it.
  - The viewport watcher resized and moved any host, also one inside a page, and
    replaced its transform. Fixed: only a host that fills the window to its bottom edge
    follows the keyboard, and the shift composes with the host's own transform. Node tests
    cover both cases. `docs/platforms.md` says so.
  - The review said that the manual check is missing from the log. Accepted as an open
    item: it is a manual check and no device was available. It stays in "Follow-ups" and in
    the entry below.
  - Rejected: none.
- **Manual check on iOS Safari and Android Chrome: not done.** No device was available to
  the agent. The checklist is in `docs/platforms.md` ("Manual checklist", the drawn text editors
  step). Record the result here when someone runs it.
- 2026-12-01: Merged into `trunk` (conflicts with FW-015 in the web example list, the shared JS list, the Pages index, `fabrum.js` and `docs/platforms.md`; both sides kept). All checks pass, with 99 browser tests in Chromium, Firefox and WebKit. Orchestrator decisions: inline text on by default in all browsers, and safe-area padding in the web examples (FW-023). The real-device check on iOS Safari and Android Chrome goes on the release checklist (FW-017).

## Follow-ups

- Run the manual checklist on a real iPhone and a real Android phone. The main risk is the
  iOS user activation: the mirror must take the focus in the `pointerup` handler.
- Selection handles for drawn editors (drag to extend the selection).
- An `EditContext` adapter for Chrome, if a real device shows a need (for example, bad
  autocorrect context in a long text).
- Mirror a window of the text for very long documents (now the whole text goes to the mirror).
- Pad the other examples by `ui.safeArea()`.
- Use a `<input type=password>` mirror for a secure drawn field, if device tests show
  predictions for the textarea.
