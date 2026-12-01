# FW-004: Rich text layout

- **Status:** Planned
- **Depends on:** none
- **Branch:** `fw/004-rich-text-layout`

## Goal

Lay out one paragraph with inline runs of different styles, with wrapping, hit tests and caret and selection rects.

## Scope

- Add `italic` to `layout.text.Style`.
- Add `layout.RichText`: runs with a byte range and a `RunStyle` (family or monospace, weight, italic, size, color, background, underline, strikethrough, link id).
- Line breaking across runs in fabrum, with the word segmentation and a character fallback. Measure pieces of one style through the text context.
- A `rich_text` render command with positioned runs. Draw it in Quartz (Core Text), Cairo (Pango), Direct2D (DirectWrite) and the test renderer.
- Queries: `hitTest`, `caretRect`, `selectionRects`, `linkAt`.
- Builder API `ui.richText(key, options, runs)` with `on_link`, and a hand cursor over links.
- Damage: a fingerprint of the runs and styles.
- Document it in `docs/layout.md` and `docs/app.md`.

## Acceptance criteria

- Headless tests with the heuristic measure: wrapping across runs, a run longer than a line, hit tests at line ends, links.
- A Quartz snapshot test or an example shows bold, italic, code and a link in one wrapped paragraph.
- The Direct2D code builds for `x86_64-windows` (cross-compile).
- `zig build test` passes.

## Log

- 2026-12-01: Planned.

## Follow-ups

- Web drawing: FW-003 renderer (Canvas2D) gets `rich_text` in FW-012 or earlier if FW-003 is merged first.
- Selection: FW-009.
