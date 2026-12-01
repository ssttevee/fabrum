# FW-005: Web DOM controls

- **Status:** Merged
- **Depends on:** FW-003
- **Branch:** `fw/005-web-dom-controls`

## Goal

Give the web platform DOM-backed native controls for the common widget set.

## Scope

- Implement the `app.native.Backend` vtable in JS and Zig: button, checkbox, switch, slider, text field, text area, search field, secure field, progress, spinner, dropdown, radio group, stepper, label, scroll view.
- `setFrame` with absolute position; `measure` with an offscreen measure container.
- Stacking of DOM elements and canvas layers in `Scene` order.
- Controlled values and composition (`compositionstart` and `compositionend`), as in `docs/hybrid-design.md` §4.
- Focus chain with `tabIndex` and `focus()`; browser focus events go back to the runtime.
- Theme from CSS system colors and `prefers-color-scheme`.
- Document it in `docs/platforms.md`.

## Acceptance criteria

- The counter and a form example run with DOM controls in Chrome, Firefox and Safari on this Mac.
- A Japanese or Chinese IME composition in a text field does not lose text (manual check with the macOS IME, recorded in the log).
- A drawn overlay covers a DOM control and gets the clicks.

## Log

- 2026-12-01: Planned.
- 2026-12-01: Design plan from a Codex child (gpt-6.1-terra, high). Its plan matched the design
  below. Decisions:
  - A handle is a number from the page script. The 64-bit element ID goes to the script in two
    halves, and the script sends it back with each event. The module keeps no table.
  - Spec and value records go through the module memory in one explicit format
    (`web/wire.zig`, with host tests). `controls.js` has the reader (`Reader`).
  - `fabrum_start` has a flag for DOM controls. Without it, `Runtime.Options.native` is null and
    widgets are drawn (`start(..., { controls: false })`). The old counter Node test uses this.
  - `Controls` takes the DOM from a `doc` object, so a fake DOM runs it in Node.
  - Menu items, alerts and catalogue widgets get a handle and no element (FW-006).
- 2026-12-01: Implemented.
  - `web.zig`: `Backend` (all calls of the vtable, `reparent` as a no-op because `present` moves
    nodes, `scrollTo`), `native_*` imports, `fabrum_native_event`, `fabrum_layer_hits`,
    `App.drawScene` (every canvas layer, with `native.CanvasDamage`), `Flags.native_controls`.
  - `canvas2d.zig`: `layer_offset`, and the `draw` import has an offset.
  - `controls.js`: one builder for each kind, probes for measure, focus, stacking with minimal
    moves, pointer routing helpers, theme from CSS system colors.
  - `fabrum.js`: the imports, `nativeEvent`, `layerHits`, tiled layers for long containers, the
    capture-phase pointer routing, Tab and Return from controls, and `host.fabrum` for scripts.
  - Examples: `form_web.zig` (one of every kind, a drawn modal dialog over them),
    `long_list_web.zig` (FW-007's list on a timer). `zig build web` installs both.
  - Tests: `test/web/controls_test.mjs` with `test/web/fake_dom.mjs` (14 checks), wire tests in
    `zig build test`. `zig build test-web-node` runs both Node scripts.
- 2026-12-01: FW-007 merged into `trunk` while this work ran. Merged `trunk` twice. Implemented
  `scrollTo` for the web scroll view (`native_scroll_to` sets `scrollLeft` and `scrollTop`; the
  scroll event reports back). The list logic of `long_list.zig` runs in `long_list_web.zig` with
  a timer in place of the task (the web has no tasks). Checked in Chromium, Firefox and WebKit:
  the view stays at the end while the last row grows (`scrollTop + clientHeight` equals
  `scrollHeight`), and after a wheel scroll up it stays at the same offset while rows grow.
- 2026-12-01: A found problem, fixed. A virtual list makes a scroll content 480,000 px long. A
  canvas layer of that size is over the limit of a canvas, and drew nothing. A container's layer is
  now a `<div>` with canvas tiles of at most 2048 px, made near the visible part. The scroll
  event makes tiles and asks for one full redraw. Checked by scrolling 48,000 px in steps.
- 2026-12-01: Browser checks (Playwright 1.65 in `.tools/pw`, not committed; pages served by
  `python3 -m http.server` from `/sub/dir/`; Chromium 148 headless shell, Firefox and WebKit
  from Playwright's own builds; `devicePixelRatio` 2). Same 12 checks in the three engines
  (13 in Chromium):
  - every kind exists, with the right element and attributes
  - typing: one text event for each `input`, the caret stays after a model echo
  - the model disables the controls when the checkbox clears, and enables them again
  - the slider moves a `<progress>` through the model
  - dropdown and radio report their index
  - button click and Return in a text field
  - simulated composition (`compositionstart`, `input` with `isComposing`, `compositionend`, a
    final `input`): no text event while composing, one event for the commit, one
    `composition_end`; the text `日本` stays in the field
  - Chromium only: a real composition through `Input.imeSetComposition` and `Input.insertText`
  - Tab and Shift-Tab walk one chain over the controls
  - a wheel scroll in the scroll view reports the offset
  - a drawn dialog: a second canvas layer, a click on a DOM button under the backdrop does not
    reach the button, a click on the drawn Close button closes the dialog, then the button works
  - the counter: a color scheme change at run time changes the background and the drawn text, and
    runs one frame; clicks on the DOM buttons work
- 2026-12-01: Numbers (`-Doptimize=ReleaseSmall`, raw and gzip, from `trunk` at 4b0b82e):

  | Module | `trunk` | this branch |
  |---|---|---|
  | counter | 233,698 (81,856) | 241,253 (84,683) |
  | form (on `trunk`: drawn widgets) | 316,309 (111,315) | 323,873 (114,326) |
  | long list (on `trunk`: drawn widgets) | 236,040 (83,648) | 243,600 (86,765) |

  The page scripts: `fabrum.js` 38.6 KB (11.5 KB gzip), `controls.js` 30.3 KB (9.0 KB gzip), both
  with comments. `zig build test-web-node` takes about 2 seconds.
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). It made three findings.
  Fixed:
  - Tab was always caught, so the keyboard could not leave the app. Added `Runtime.focusWraps`
    and the `fabrum_focus_wraps` export. At the ends of the chain (and not in a modal scope), the
    page lets the browser move focus on. Shift-Tab at the start turns the host's tab stop off for
    one tick. A Firefox check found that a scroller was a tab stop: the scroll view has
    `tabindex=-1` now. Checked in the three browsers with inputs before and after the app.
  - The theme listener (`matchMedia`) kept the `Controls`. Added `Controls.dispose()` and
    `Fabrum.dispose()`; a test checks that no listener stays.
  Rejected:
  - "Touch scrolling is disabled inside controls because the host has `touch-action: none`." The
    browser takes the `touch-action` values only up to the nearest scroll container, so the scroll
    view's `pan-x pan-y` works. Checked in Chromium with a touch scroll gesture through the
    DevTools protocol: `scrollTop` 101 from empty space, 98 from a text field.
- 2026-12-01: IME. A real composition needs a person. Not checked: macOS Japanese IME in Chrome
  and Safari (typing "nihon", converting and committing in the name field and in the text area,
  and checking that no text is lost). This stays open for the user.
- 2026-12-01: Merged into `trunk`. Orchestrator decisions: FW-014 reuses `Runtime.focusWraps` for the Tab exit from drawn focus. The real IME check (macOS Japanese IME in Chrome and Safari.app) goes on the release checklist (FW-017).

## Follow-ups

- Real IME check on macOS (Chrome and Safari), and a pass in Safari.app. Record it in this log.
- Keyboard exit from drawn focus: Tab from a drawn element still wraps (FW-014 sets the policy).
  Tab from a DOM control leaves the app at the ends of the chain (`Runtime.focusWraps`).
- Menu items, alerts and file choosers (FW-006). `menu_item` and `alert` make a handle and no
  element now.
- Canvas tiles for a very wide container (more than 2048 px on the x axis) are made the same
  way, but only the y axis was tested.
- Playwright tests in the repository (FW-006) can reuse `test/web/controls_test.mjs` cases and the
  scripts that this item ran by hand (`interact`, `list`, `theme`).
- Fonts: controls and probes measure before web fonts load. A re-measure after
  `document.fonts.ready` is not done.
- Held writes during a composition are tested only in Zig (`hybrid_test.zig`), not in a browser.
