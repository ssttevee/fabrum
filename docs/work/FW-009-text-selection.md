# FW-009: Selection and copy across text

- **Status:** Merged
- **Depends on:** FW-004, FW-007
- **Branch:** `fw/009-text-selection`

## Goal

Select drawn text and rich text across blocks and list rows, and copy it.

## Scope

- Selection scope on a container (`selectable = true`).
- Positions as (element key, byte offset), stable when a virtual list adds and removes rows.
- Drag, double click (word), triple click (paragraph), Shift+click, select all.
- Copy as plain text in document order, with `copy_text` overrides.
- Selection rects drawn under text in the theme's selection color.
- Document it in `docs/app.md`.

## Acceptance criteria

- Harness tests: a selection across three blocks, across list rows that scroll out of view and back, copy output.
- A manual check on AppKit (recorded in the log).

## Log

- 2026-12-01: Planned.
- 2026-12-01: Plan from a Codex child (gpt-6.1-terra, design). I took most of
  it. Decisions:
  - Plain text: inside a selectable scope, `ui.text` and `ui.print` make a
    one-run `layout.RichText` (only with `overflow = .visible`). Hit tests
    and selection boxes then come from the paragraph code. Outside a scope
    nothing changes, so there is no cost for apps that do not select.
  - Unit identity: a keyed unit uses its element ID. An unkeyed unit uses a
    hash of its nearest keyed ancestor and its ordinal among unkeyed units
    under that ancestor. In a list row this is the row key plus the place in
    the row, so it is stable when rows move.
  - Text in an element that takes clicks, pointer drags or focus is not a
    unit. The press on such text keeps its old meaning. This is the rule that
    keeps buttons, links in clickable rows and text fields working.
  - Document order: a scope is a list of segments (each unit outside a
    list, and each list). Keys are (segment, row index, place in row, byte
    offset). An end that is not declared is found again by its list and its
    row ID (`list.State.ids`). The selection ends if its row, its list or
    its scope is gone.
  - Copy for rows that are not declared: the list option
    `copy_text: fn (context, index) []const u8` gives the whole row, units
    joined with newlines. An end row that is not declared is sliced with the
    row offset noted when the end was last declared. Without `copy_text`
    those rows are skipped. A unit option `copy_text` (on `ui.richText`)
    replaces the text of a whole paragraph when it is fully selected; a part
    gives the shown text.
  - Drawing: the paragraph content has `setSelection`; the selected boxes
    go into `Laid.backgrounds` after the run backgrounds and in the
    fingerprint, so the damage sees them. The runtime sets them after the
    layout and before the commands, so there is no frame of lag.
  - Theme: new `Theme.selection` (null means the accent at alpha 80) and
    `selectionColor()`. There is no key-window signal in the runtime, so
    there is no dim color (rejected; follow-up).
  - Public calls: `Runtime.listRowId`, `Runtime.selectedText`,
    `Runtime.clearSelection`, `Runtime.selectAllText`, and the same three
    selection calls on `Update`.
  - Auto-scroll: `selection.autoScroll` runs at the start of each frame
    while a drag holds the pointer outside its scroll container. It uses the
    frame time and `frameAt(+16 ms)`. Each pointer move also makes a frame,
    so hosts that ignore `nextFrame` (AppKit and GTK, FW-019) still scroll
    while the pointer moves. A still pointer does not scroll there.
    Drawn and native (reconciler) scroll containers both work.
  - Keys: copy, select all and Escape are taken in `keyEvent` after the
    focused element and the shortcuts, never while a native element has
    focus. Escape clears the selection before it clears focus.
  - Touch: no selection by touch (a drag pans). Not built.
  - Web: not built. The `selectable` flag and the unit model map to a DOM
    subtree later (FW-012).
- 2026-12-01: Implemented `src/app/selection.zig`, hooks in `runtime.zig`,
  `ui.zig`, `list.zig`, `message.zig`, `rich_text.zig` (`setSelection`),
  `native.zig` (theme). `app.testing.findText` now also finds a rich text
  paragraph, so tests of apps that use scopes still find their text.
- Tests (`src/app/selection_test.zig`, 20 tests, and one in `rich_text.zig`
  and one in `examples/long_list.zig`): three blocks forward and backward;
  `copy_text` of a paragraph; the highlight fill in the commands; word and
  paragraph; Shift+click; select all, copy, Escape; link click and link drag;
  button text; a press away; rows scrolled out and back with the highlight;
  rows between far ends from `copy_text`; rows added above; a row removed
  from the end; a selection whose rows are gone; select all in a list; drag
  auto-scroll; a native scroll view.
- Review by a Codex child (gpt-6.1-terra). Four findings, all real, all fixed:
  - Auto-scroll asked for the next frame, but `frame` cleared the wake time
    after that. A still pointer scrolled once. Fixed: `scheduleWake` runs
    after the reset. A test checks `Core.wake`.
  - A scope inside a list row had no order, as its units took the outer
    list segment. Fixed: such units are plain units of the inner scope. A
    test covers it.
  - Select all failed when an empty list was the first or last part of a
    scope. Fixed: empty parts are skipped. A test covers it.
  - A press selected text under an element that covers it (a floating
    button). Fixed: `unitAt` takes the topmost content or painted or
    interactive container, and selects only when it is the text unit. A test
    covers it.
  - Rejected findings: none.
- `zig build test` passes on `none` (347 tests), on AppKit (the default) and
  with `-Dplatform=gtk` (357 tests; Homebrew GTK on this Mac).
- Manual check on AppKit: `zig build examples` and
  `FABRUM_LONG_LIST_SNAPSHOT=<png> ./zig-out/bin/long-list`. The app ran, the
  stream ran for 80 ticks, select all ran, and the snapshot shows the text of
  the last rows with the selection fill under the glyphs, over the native
  `NSScrollView`. Not checked by eye (no screen access): a real mouse drag,
  double click, and a drag past the edge on AppKit. The cut word at the right
  edge ("streamec") is the known FW-019 note.
- 2026-12-01: Merged into `trunk`. Orchestrator answers: a richer offset map for list `copy_text` comes when an app needs it (follow-up). Text in a clickable row stays not selectable for now. Cmd+C and the Edit menu on AppKit need FW-021 (no key path for drawn content on AppKit before it).

## Follow-ups

- Dim color for a window that is not key (needs a key-window signal from the
  hosts).
- AppKit and GTK: a still pointer does not auto-scroll until FW-019 makes the
  hosts honor `nextFrame`.
- Manual check of a real drag, double click and auto-scroll on AppKit, and
  all of it on GTK and Win32 (only the headless tests ran there).
- `copy_text` of a row that is not declared: a row offset that assumes the
  row text is the units' shown text. A richer map (for units with their own
  `copy_text`) can come if an app needs it.
- A keyed text API (`ui.text` with a key) so that unkeyed text above other
  text in a row can keep its identity when the row changes.
- Lists in the rows of another list: their rows that are not declared are not
  in a copy.
- Selection by touch (long press and handles).
- Web: DOM selection for rich text (FW-012).
- Accessibility (FW-014) can read `Runtime.listRowId` and `ListInfo`.
