# FW-010: Grid content for terminals

- **Status:** Planned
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

## Follow-ups

- z2d and ThorVG renderers in their own repositories.
