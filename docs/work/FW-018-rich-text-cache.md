# FW-018: Rich text layout cache

- **Status:** Planned
- **Depends on:** FW-004, FW-007
- **Branch:** `fw/018-rich-text-cache`

## Goal

Make a transcript of many rich text paragraphs cheap: lay out a paragraph again only when its text, runs, styles or width change.

## Scope

- A runtime cache of laid-out rich text, keyed by the content fingerprint and the width.
- Decide the measure cache size, or add a piece cache for rich text, so a view with more than 1,024 distinct words does not thrash the cache.
- Direct2D and Cairo: reuse native text layouts for fragments where it helps.
- Add rich text rows to the virtual list benchmark (`zig build bench`) and to `docs/performance.md`.

## Acceptance criteria

- A frame with 10,000 rich text rows in the virtual list, with one row that grows at 30 Hz, stays under the target in `docs/roadmap.md` section 6.2, or the log explains the number.
- `zig build test` passes.

## Log

- 2026-12-01: Planned, from the open question of FW-004 (measure cache of 1,024 entries, layout again on each frame).

## Follow-ups

- None yet.
