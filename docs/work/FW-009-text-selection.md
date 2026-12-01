# FW-009: Selection and copy across text

- **Status:** Planned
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

## Follow-ups

- None yet.
