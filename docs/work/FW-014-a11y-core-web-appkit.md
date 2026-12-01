# FW-014: Accessibility of drawn content: core, web and AppKit

- **Status:** Merged
- **Depends on:** FW-004, FW-005
- **Branch:** `fw/014-a11y-core-web-appkit`

## Goal

Make drawn content accessible: semantics, an accessibility tree, and bridges for the web and AppKit.

## Scope

- Semantics in declarations: role, label, value, states, actions.
- Drawn widgets and text set their semantics.
- A tree for each frame, with changes for the platform.
- Web bridge: an ARIA DOM mirror for drawn content.
- AppKit bridge: `NSAccessibilityElement` children of the host view.
- Virtual list row counts.
- `Harness` queries by role and label.
- Document it in `docs/app.md` and the design record.
- A keyboard exit policy for drawn focus on the web: Tab must be able to leave the host element (from FW-003).
- Reuse `Runtime.focusWraps` (from FW-005) for the Tab exit from drawn focus.

## Acceptance criteria

- VoiceOver reads and presses a drawn button and reads a rich text paragraph on macOS and in Safari (manual, recorded in the log).
- Harness tests for the tree and its changes.

## Log

- 2026-12-01: Planned.
- 2026-12-01: Plan from a Codex child (design). Decisions: semantics in the
  declaration (`Ui.Container.a11y`, `Ui.textAs`, `RichTextOptions.a11y`);
  a platform-neutral tree in `src/app/a11y.zig`, built after layout; a diff
  by node ID; a pull model (the platform reads `Runtime.accessibilityTree` and
  `accessibilityDiff` after a frame) in place of a new `native.Backend`
  vtable, because the tree has no link to native elements and a `none`
  host can read it too.
- 2026-12-01: Core done. `a11y.zig` has `Role`, `Semantics`, `Node`, `Tree`,
  `Diff`, the build and the actions. Drawn widgets and the virtual list set
  semantics. Widget options got a `label` where they had none. A container with
  `on_click` and no `a11y` is a button. Roles that swallow their content
  (`text_input`, `slider`, `spin_button`, `popup_button`, `progress`, `image`)
  keep the glyphs of the widget out of the tree. A focus inside such a role is
  the focus of the node that holds it. `Harness` has `findRole`, `expectRole`,
  `findLabel`, `a11yTree`, `a11yDiff` and `a11yAction`. 14 tests in
  `src/app/a11y_test.zig`.
- 2026-12-01: Web bridge done: `web/a11y.js` (the mirror), the batch in
  `web/wire.zig`, the imports and exports in `web.zig`, the mirror and the Tab
  exit in `fabrum.js`. Tab at the end of the Tab order leaves the app through
  `Runtime.focusWraps` (this item owns the policy now). `Runtime.focusWraps` is
  also true when there is nothing to focus. The mirror skips the nodes that
  `isDomOwned(id)` names: FW-012 can set it for its DOM text. `test/web/a11y_test.mjs`
  has 12 tests on the fake DOM, with the form example's wasm module (in
  `zig build test-web-node`).
- 2026-12-01: AppKit bridge done: `FabrumAXElement` in `shell.m`, overrides of
  `accessibilityChildren` on the host view and on the document view of a native
  scroll view, `accessibilityHitTest:`, `accessibilityFocusedUIElement`, actions
  and the three notifications. The first query from a client turns the tree on.
  `test/native_appkit_a11y.zig` (`zig build test-appkit-a11y`) reads the tree
  through the `NSAccessibility` API of the host view in a real window, presses,
  focuses, steps and sets values, checks the hit test and the notifications. It
  passes on this Mac, with a native text field and a list in a native scroll view.
- 2026-12-01: Real browser check with `playwright-core` in `.tools/pw` (not
  committed) and the installed Chrome, on the form example with drawn widgets:
  `ariaSnapshot` of the mirror shows `checkbox "Enable editing" [checked]`,
  `switch`, `textbox`, `slider`, `spinbutton`, `radio` in a `group`, `progressbar`,
  `button "Save"`; a click on `button "Save"` changes the app; Tab enters the app
  at the first element, walks all the elements, and leaves to the next page element;
  Shift-Tab leaves backward and enters at the last element; Space presses the focused
  button. No error in the console.
- 2026-12-01: Frame cost (`zig build bench`, `bench/accessibility.zig`, median of 300
  frames, ReleaseFast, M1 Pro): virtual list of 10,000 rows 0.022 ms off, 0.030 ms on
  (85 nodes); form of drawn widgets 0.019 ms off, 0.023 ms on (41 nodes). About 0.1
  us for each node. In `docs/performance.md`.
- 2026-12-01: Docs: `docs/app.md` (Accessibility), `docs/hybrid-design.md` (section 23),
  `docs/platforms.md` (web and AppKit), `docs/guides/accessibility.md`,
  `docs/performance.md`.
- 2026-12-01: Tests that pass: `zig build test` (also with `-Dplatform=none` and
  `-Dplatform=gtk`), `zig build test-web-node`, `zig build test-appkit-a11y`,
  `zig build test-windows` (all AppKit window tests), and a cross build for
  `x86_64-windows-gnu`.
- 2026-12-01: Review by a Codex child (`git diff trunk...HEAD`). Three findings:
  - Fixed: a click on a nested mirror element pressed the element around it too. The
    mirror stops the event after a press. A click on a text inside a button still
    presses the button (test added).
  - Fixed: `exitFocus` could choose a disabled or hidden element and the Tab was lost.
    It now skips elements that are disabled, hidden, inert or `aria-hidden`, checks that
    focus moved, and lets the browser's Tab go on when no element takes it (test added).
  - Rejected: "an annotated native container (a list in a native scroll view) is not
    in the AppKit hierarchy and its rows are unreachable". The list is an element that
    stands in for the scroll view, and the rows are its children. The AppKit test reads
    them through the API (`AXList` with `AXListItem` and the row texts). What is lost is
    the scroll area behavior of the native scroll view. This is a follow-up.
  - The review found no arena lifetime error and no wire format error.
- 2026-12-01: Merged `trunk` (39ba567: FW-006, FW-010, FW-012, FW-020). Conflicts in
  `build.zig`, `src/app.zig`, `fabrum.js`, `docs/performance.md` and `docs/platforms.md`
  resolved so that both sides stay. `a11y.js` is in the `shared` list, so the service
  worker caches it. The a11y Node test and `bench-accessibility` run beside the new ones.
- 2026-12-01: Changes after the orchestrator's answers:
  - DOM text: the placeholder of a `Spec.rich_text` has the node flag `dom_text` (wire bit
    14). The mirror makes no element for it, so DOM text is never read twice. The app sets
    nothing. Tests: `dom_text_test.zig`, `a11y_test.mjs`.
  - AppKit: the tree stays on when VoiceOver runs at window start. The first client query
    turns the tree on, and `axState` asks for a frame at once (the AppKit test reads the tree
    in the next step).
  - Grid: `ui.grid` has a `label` option and is a focusable `text_input` node. Test in
    `grid_test.zig`.
  - Found by the browser tests (Firefox and WebKit, `test-web`): a press ended when
    the mirror moved DOM focus into the host (the host's `blur` called `pointerCancel`), and
    the mirror took focus back from a dialog or a menu. Now the `blur` ignores focus that
    moves inside the host, and the mirror moves DOM focus only from the host, its elements or
    the body. My mirror text holder used `data-fabrum-text`, which the DOM text tests use for
    paragraphs: renamed to `data-fabrum-a11y-text`.
  - Merge review (Codex child, merge and the three changes) found two real defects, both
    fixed with tests: a node after a skipped (DOM text) sibling was placed first in the mirror,
    and a focus change that the mirror declined (focus was in a page field) was not tried
    again. It found no lost hunk.
  - Tests that pass after the merge: `zig build test` (also `-Dplatform=gtk`),
    `zig build test-windows`, `zig build test-appkit-a11y`, `zig build web test-web-node`,
    `FABRUM_WEB_ENGINES=firefox,webkit zig build test-web` (34 + 18 tests). Chromium was not
    run, as agreed.
- 2026-12-01: Merged `trunk` again (7f20618: FW-013, FW-015, FW-018). The accessibility start
  flag is now 64 (inline text has 32). The a11y calls in `ui.zig` use the shown text of
  `makeRich`. The review confirmed that a cached rich text entry stays valid until
  `a11y.build` in the same frame. The mirror takes DOM focus only from the body, the host and
  its own elements, so the hidden text input of a drawn editor (`input.js`) keeps the keyboard.
  Tests: a Node test with a foreign textarea in the host, and a Chromium check of the phone
  example with `inlineText: true` (tap, type, the textarea keeps focus and gets the text). All
  pass: `zig build test` (also `-Dplatform=gtk`), `test-windows`, `web test-web-node`, and
  `test-web` in Chromium, Firefox and WebKit. The merge review found no defect.
- Manual checks that are open (they need a person with VoiceOver):
  1. macOS app: build the AppKit accessibility test window (`zig build run` of an
     example with drawn widgets, or `zig build test-appkit-a11y` and stop it at the
     first step). Press Command-F5 to start VoiceOver. Press Control-Option-Right
     until it reads the drawn button. Check that it says the role and the name. Press
     Control-Option-Space. Check that the button acts (the click count rises).
  2. Same window: move to the rich text paragraph. Check that VoiceOver reads the
     paragraph, then the link `the docs` as a link. Press Control-Option-Space on the
     link. Check that the link handler runs.
  3. Same window: move to the slider. Press Control-Option-Right in the slider with
     Control-Option-Shift-Down (interact). Press Up and Down. Check that the value
     changes and VoiceOver reads it.
  4. Same window: move into the list. Check that VoiceOver reads the rows, and that the
     rows have "n of 500" in their help text.
  5. Safari: build the web examples (`zig build web`), serve `zig-out/web/form/`, start
     VoiceOver, open the page with the `drawn.html` page of the item log (the form with
     `controls: false`). Check that it reads the same roles and names as the Chrome
     snapshot, and that Control-Option-Space presses `Save`.
  6. Safari: press Tab. Check that focus goes through the drawn elements and then to
     the next element of the page, and that VoiceOver follows the focus.
- 2026-12-01: Merged into `trunk` after two merges of `trunk` into the branch (the accessibility start flag moved to 64; the a11y calls use the FW-018 rich text cache path). All checks pass after the merge. The VoiceOver checks go on the release checklist (FW-017).

## Follow-ups

- GTK and Win32: FW-016.
- AppKit: a list in a native scroll view is an element in place of the scroll view.
  Splice the native `NSScrollView` in, and give the rows to its document view, so the
  scroll area behavior of the native scroll view stays. Add `accessibilityScrollToVisible`
  for the elements.
- AppKit: give `NSTextField`s of `widgets.textField` the accessibility label from the
  placeholder, and the native widgets the `label` option.
- Web: set `isDomOwned` for the rich text that FW-012 shows as DOM text, and skip the
  mirror text for it. Check with a screen reader that a link in DOM text and a link node
  do not read twice.
- Web: a text editor with a hidden `<textarea>` (FW-013) should be the one element that
  holds the focus of a drawn text input, and the mirror should leave the text input
  node to it.
- Row count attributes: AppKit has no standard row count for a plain list. Check what
  VoiceOver reads for `AXListItem` rows and `AXRowCount`.
- Playwright snapshots are not in the repository (FW-006 owns the browser tests). Add
  `ariaSnapshot` checks of the mirror there.
