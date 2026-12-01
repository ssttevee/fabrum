# FW-010: Grid content for terminals

- **Status:** Merged
- **Depends on:** FW-003
- **Branch:** `fw/010-grid-content`

## Goal

Draw a cell grid (a terminal screen) on all built-in renderers, with damage by row.

## Scope

- `layout.Grid` with cells (grapheme, fg, bg, flags, wide), a cursor and a monospace font, as a view on app memory.
- Row fingerprints for damage.
- Draw it in Quartz, Cairo, Direct2D, Canvas2D and the test renderer, with runs of one style.
- `cellSize` from the text context.
- A raw key mode for a focused drawn element.
- `examples/grid.zig`.
- Document it in `docs/layout.md` and `docs/guides/custom-content.md`.

## Acceptance criteria

- Headless tests for runs and damage.
- The example runs on AppKit and on the web; 200 x 60 cells with one row that changes at 60 Hz redraw only that row.
- The Direct2D code builds for `x86_64-windows`.

## Log

- 2026-12-01: Planned.
- 2026-12-01: Codex design plan (gpt-6.1-terra). Kept the design: one `rich_text`
  command per grid row, so no renderer needs new code. The plan warned that
  fragment width does not force glyph advance and that ASCII runs can drift.
  Decision: ASCII runs of one style are one fragment, since a monospace font
  has one advance. Every other cell is its own fragment at its cell x.
- 2026-12-01: Added `src/layout/grid.zig`: `Cell`, `CellColor`, `Flags`, `Cursor`,
  `View` (a `fill_row` callback and an optional `row_fingerprint`), `Options`,
  `CellMetrics` (`cellMetrics`, `fit`), `layoutRow`, `Cache` and
  `Content(TextContext)`. The grid vtable on `layout.Content` makes
  `RenderCommand.Iterator` emit one `rich_text` command per row.
- 2026-12-01: `cellSize` is generic over `measureText` (ten `M` characters) and
  `fontAscent`; a text context can add `cellSize(style)` to override. This
  replaces per-renderer native code: Quartz, Cairo, Direct2D and Canvas2D
  already measure and draw rich text fragments.
- 2026-12-01: Box drawing and block elements (U+2580 to U+259F, and the
  straight light and heavy lines U+2500 to U+251B) are drawn as rectangles
  in the layout. The rectangles overlap by half a point: touching rectangles
  left seams at fractional pixel edges (seen on AppKit).
- 2026-12-01: Runtime: `Ui.grid(key, options, view)`, a per-id `GridState`
  (row cache, last reported size), `on_resize` after layout, and `Focus.raw`.
  `Focus.raw` makes `on_key` take every key (Tab, Escape, command keys,
  modifier keys, unknown keys) and the releases. The keymap, shortcuts and
  the runtime's own keys do not see them. The FW-021 work is merged
  (`Focus.on_key` plus `textInput` on AppKit); raw mode adds only these
  bypasses in `routeKey` and `keyEvent`, about 20 lines in `runtime.zig`.
- 2026-12-01: Tests: grid layout (backgrounds merge, style runs, wide cells,
  inverse, faint, invisible, decorations, cursor shapes, box drawing),
  damage (one changed row gives one region, the cursor move gives two rows,
  the row cache lays out only the changed row), `src/app/grid_test.zig` (raw
  keys, resize report, fingerprints), a Quartz pixel test, the example tests,
  a Node test of the Canvas2D buffer (`test/web/grid_test.mjs`, in
  `zig build test-web-node`) and the guide snippet.
- 2026-12-01: Checked on AppKit with `zig build run-grid` (snapshot with
  `FABRUM_GRID_SNAPSHOT`): colors, attributes, wide characters, box drawing and
  the hollow cursor look right. Real key events on AppKit were not sent by hand.
  The headless harness sends keys.
- 2026-12-01: Direct2D: `zig build -Dtarget=x86_64-windows` builds. GTK:
  `zig build test -Dplatform=gtk` passes (Homebrew GTK). No Direct2D or
  Cairo pixel test of a grid row was added: both draw the same `rich_text`
  data as the tested rich text.
- 2026-12-01: Performance (`zig build bench`, 200 x 60 cells, one row changes in
  each frame, headless): with row fingerprints 0.008 ms median, 1 row read, 1 row
  laid out, 1 damage region of 2.1 % of the grid. Without fingerprints 0.30 ms
  median (60 rows read and hashed, 1 laid out). Added to `docs/performance.md`.
- 2026-12-01: Merged `trunk` (FW-012, FW-019 and FW-021 work). Conflicts in
  `build.zig` and `docs/examples.md` only; both sides kept.
- 2026-12-01: Codex review (gpt-6.1-terra) found three points.
  - Fixed: the cached row kept the borrowed `font_family` pointer. The row now
    copies it into its own arena (test added).
  - Fixed: `SliceSource.view` divided by zero for zero columns. It gives zero rows.
  - Rejected: a release goes to the raw element that has focus at release time,
    not to the one that got the press. A terminal app tolerates an unmatched
    release, and tracking the recipient adds state to the runtime. `Focus.raw`
    now says that an element that loses focus should forget its held keys.
- 2026-12-01: Merged into `trunk` (a conflict in the web example list of `build.zig`). The orchestrator made `examples/web/grid.html` a PWA page like the others and linked it from the Pages index. Orchestrator answers: the generic `cellMetrics` is accepted. Key release tracking for `Focus.raw` is a follow-up.

## Follow-ups

- z2d and ThorVG renderers in their own repositories.
- Selection of cells (a `selection_rects` equivalent for a grid).
- Dashed, double and rounded box-drawing characters (U+2504 to U+257F) use the font.
- Ligature control: a font with ligatures may join `->` in an ASCII run. A text
  option to turn them off per renderer is needed.
- Cursor blink in the runtime (the app toggles `Cursor.visible` today).
- Row `Laid` memory is kept for every row: a scrollback of very many rows
  should use a smaller view than the whole buffer.
- Cairo and Direct2D pixel tests of a grid row.
