# FW-012: Rich text and selection on the web

- **Status:** Planned
- **Depends on:** FW-004, FW-005, Q1
- **Branch:** `fw/012-web-rich-text`

## Goal

Show rich text on the web with selection and copy.

## Scope

- If Q1 is DOM text: rich text paragraphs as DOM elements, measured by the browser, with browser selection and copy; links as elements.
- If Q1 is canvas text: `rich_text` in the Canvas2D renderer and fabrum's selection (FW-009).
- Document the choice in `docs/platforms.md`.

## Acceptance criteria

- Selection across blocks works with mouse and touch (Playwright plus the manual checklist).

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
