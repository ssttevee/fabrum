# FW-012: Rich text and selection on the web

- **Status:** Merged
- **Depends on:** FW-004, FW-005
- **Branch:** `fw/012-web-rich-text`

## Goal

Show rich text on the web with selection and copy.

## Scope

- Rich text paragraphs as DOM elements (a `<div>` with `<span>` runs), measured by the browser, with browser selection and copy (Q1: DOM text).
- Links as elements that send `on_link`.
- A selection scope maps to a DOM subtree, so a browser selection can cross blocks and list rows.
- `rich_text` in the Canvas2D renderer only for rich text inside drawn widgets, if needed.
- Document the choice in `docs/platforms.md`.

## Acceptance criteria

- Selection across blocks works with mouse and touch (Playwright plus the manual checklist).

## Log

- 2026-12-01: Planned.
- 2026-12-01: Design plan from a Codex child (gpt-6.1-terra, high). Decisions:
  - A built-in `Spec.rich_text` (after `scroll_view`, before `extension`), not an `ExtensionClass`.
    A backend gets it only when `VTable.dom_text` is true. The web sets it with DOM controls.
    Drawn text stays when the backend has no DOM text (desktop, `controls: false`).
  - `Ui.richText` declares the element unless an element around it takes clicks, drags or focus.
    `Ui.text` and `Ui.print` do the same in a selection scope (with `overflow == .visible`).
    Rich text ignores `overflow` on the desktop too, so there is no loss.
  - Text outside a scope is DOM text too (find, screen reader), with `pointer-events: none`.
  - Unkeyed paragraphs get an ID from the nearest keyed ancestor and their place among the unkeyed
    ones (`Core.dom_ordinals`), so they keep their element between frames.
  - Links: `Event.link` (kind 9) and `Handlers.on_link`. The link style is applied in the module.
  - Selection: the browser owns it. DOM paragraphs are not selection units, so fabrum's selection
    code, `Runtime.selectedText` and `selectAllText` do nothing on the web. A scope is not a DOM
    subtree (native elements are siblings, in scene order). Scene order is document order, so
    a browser range across paragraphs and rows works.
  - Copy: a `copy` handler builds text from the DOM range. A whole paragraph gives `copy_text`.
  - Measure: a hidden probe with the same CSS, cached by content hash, width, height limit and
    theme. The Codex plan asked for a batched read (one layout for all new paragraphs). That is not
    possible with the synchronous `Backend.measure`, because layout learns widths as it goes. A
    cached frame reads nothing. Only new content or a new width forces a layout of the small probe.
  - Virtual list: accept the browser limit (rows outside the DOM cut the selection) and document it.
    Pinning selected rows would mount an unbounded range.
  - Touch: the page does not take the press (no `preventDefault`, no capture, no long press timer)
    on DOM text. The host keeps `touch-action: none`; the scroll view has `pan-x pan-y`.
- 2026-12-01: Done:
  - Zig: `Spec.rich_text`, `Spec.RichText`, `Spec.RichRun`, `Event.link`, `Handlers.on_link`,
    `VTable.dom_text` and `Backend.domText` (`src/app/native.zig`); `Ui.domParagraph`, `domId`,
    `domTextHere` (`src/app/ui.zig`); the wire record (`wire.zig`); `NativeContent` limits for
    `rich_text`; link events in the runtime; `Widgets.native_dom_text` and
    `NativeTree.domTextBackend` in the test harness; `src/app/dom_text_test.zig` (4 tests).
    The AppKit, GTK and Win32 backends make no element for it.
  - JS: `src/app/platform/web/text.js` (record reader, element, piece reuse, measure, copy);
    small edits in `controls.js` (kind list, event, CSS, measure hook, copy handler) and `fabrum.js`
    (Tab in a paragraph goes on in the page). `build.zig` installs `text.js` and adds the
    `transcript` example and the `test-web-text` step.
  - Example: `examples/transcript_web.zig` and its page: 3,000 messages in a selectable
    `widgets.list`, bold names, code spans, links, a Markdown `copy_text`, streaming into the last message.
  - Tests: `zig build test` passes (the four new tests included). `zig build test-web-node` passes:
    `test/web/text_test.mjs` has 10 checks on the fake DOM (runs and styles, links, growth keeps nodes,
    order, rows leave the DOM, measure cache and theme reset, copy text, listeners).
    `test/web/text_browser_test.mjs` has 9 checks in each of Chromium, Firefox and WebKit, and 2 in
    Chromium with a touch profile: 29 pass. It checks styles and no clipped text, a link click, a
    mouse drag across paragraphs with copy (Markdown for the whole middle message), the selection
    staying while the last message streams, an edit of a text node that keeps a selection, find
    in page (`window.find`), the rows that leave the DOM, no console errors, a touch press that the
    page leaves to the browser, and a swipe that scrolls the list.
  - Playwright 1.65.1 is in `.tools/web-test` (not committed). FW-006 adds `test/web/setup.mjs` and
    `package.json` for the same place. The browser test needs `zig build web` first.
- 2026-12-01: Numbers (`-Doptimize=ReleaseSmall`, from this branch):

  | Module | raw | gzip |
  |---|---|---|
  | counter | 262,841 | 94,089 |
  | form | 339,460 | 123,277 |
  | long list | 266,905 | 95,706 |
  | transcript | 276,168 | 100,464 |

  `text.js` is 13.4 KB (5.0 KB gzip). I did not build `trunk` for a baseline: the size of `trunk`
  moved with FW-007 and FW-009, and an extra checkout is not allowed. Frame cost of the transcript
  in headless browsers: the time of each `requestAnimationFrame` callback (the frame, the DOM writes
  and the measure) over 5 seconds, with the last message streaming 30 times a second. The same wasm
  with `controls: false` draws the text on the canvas, as a baseline:

  | Engine | DOM text avg (p95, max) | canvas text avg (p95, max) |
  |---|---|---|
  | Chromium | 0.85 ms (1.7, 6.1) | 0.67 ms (1.1, 1.5) |
  | Firefox | 2.4 ms (8, 23) | 1.8 ms (4, 14) |
  | WebKit | 1.5 ms (3, 6) | 0.8 ms (2, 6) |

  The callback does not include the browser's own style, layout and paint after it.
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). It made three findings.
  Fixed:
  - A text node edit set `data`, which moves every range boundary in the node to its start. A selection
    in a message that streams could collapse. `editText` now replaces only the part after the common
    start (`replaceData`). A browser test checks both the fix and that setting `data` loses the selection.
  - The measure cache key had no height limit, but the probe used it. The key has it now.
  Rejected:
  - "Rich text ignores `overflow` on the web." `layout.RichText` ignores `overflow` on every platform
    (see its doc comment), so the DOM text has the same behavior.
  The reviewer could not run `test-web-node` (a cache permission error in its sandbox). I ran it.
- 2026-12-01: Merged into `trunk`. The orchestrator checked the GTK build and the Win32 cross build after the merge; both pass. Orchestrator answer: no `selectionchange` bridge now; it comes when an app needs `Runtime.selectedText` on the web. FW-006 folds `test-web-text` into its Playwright setup and the CI web job.

## Follow-ups

- Touch selection handles and the long press need a real device: Android Chrome and iOS Safari. Check
  that a long press on a message selects a word, the handles move the selection, and the copy menu
  gives the text. Chromium emulation shows no handles. Record the result here.
- `Runtime.selectedText` and `selectAllText` do not see the browser's selection. A bridge (a
  `selectionchange` listener that sends the text to the module) is possible if an app needs it.
- Links are tab stops of the browser, not of fabrum's focus chain. The runtime does not know their focus.
- The probe is not measured again when a web font loads (`document.fonts.ready`).
- A batched measure (one layout for all new paragraphs) needs an asynchronous measure in the layout
  engine. A first frame of many new paragraphs forces one small layout for each.
- A drag can leave one scope and select text in another. The browser decides. A `selectstart` guard
  could limit it to one scope.
- Rows that leave the DOM cut a selection that spans many rows. Keeping the selected rows mounted
  needs a bounded policy in the list.
- A paragraph that shows more than one text node per word (the example makes one piece for each word)
  makes more DOM nodes than needed. An app can merge pieces with the same look.
