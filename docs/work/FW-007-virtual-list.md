# FW-007: Virtual list

- **Status:** Planned
- **Depends on:** FW-002
- **Branch:** `fw/007-virtual-list`

## Goal

Show lists with 10,000 rows or more, with variable heights and stick to bottom, at a cost that does not grow with the row count.

## Scope

- `widgets.list` (and a drawn variant) with `count`, `key`, `estimate`, `row`, `stick_to_bottom`, `overscan`.
- Height cache for each row key; spacers for rows outside the viewport.
- An anchor (row key plus offset) keeps the view still when rows above change.
- Stick to bottom; a user scroll up releases it.
- `ctx.scrollToIndex`.
- Works in drawn scroll containers and native scroll views (AppKit, GTK, Win32; web after FW-005).
- Benchmark: 10,000 rows of mixed heights with one row that grows at 30 Hz. Add it to `zig build bench` and `docs/performance.md`.
- Document it in `docs/app.md` and a guide.

## Acceptance criteria

- Harness tests: scroll positions, the anchor when rows above grow, stick to bottom, a row key that moves.
- The benchmark shows a frame under 4 ms headless for 10,000 rows (or the log explains why not and what the number is).
- A manual check on AppKit with a native scroll view (recorded in the log).

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
