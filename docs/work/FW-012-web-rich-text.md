# FW-012: Rich text and selection on the web

- **Status:** Planned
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

## Follow-ups

- None yet.
