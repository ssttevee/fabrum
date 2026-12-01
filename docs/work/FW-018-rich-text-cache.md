# FW-018: Rich text layout cache

- **Status:** Merged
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
- 2026-12-01: Plan from a Codex child (gpt-6.1-terra). Decisions:
  - Key the paragraph cache by a hash of the pieces and styles, not by the element key. The hash is checked against the entry's own copy. Two equal paragraphs share an entry.
  - The entry owns the text, runs, styles, prepared words and up to four layouts (one arena for each width). A frame-local `Content` points to it and keeps the selection.
  - Evict only at `beginFrame`, by LRU, with 2,048 entries and 32 MiB as the limits. Nothing leaves a cache in a frame, so no view or selection unit can point to freed data.
  - No separate piece cache: the paragraph cache removes most measures. The measure cache grows from 1,024 to 4,096 entries, and evicts the oldest eighth at once (the old code scanned the whole table for each insertion; at 4,096 entries this cost 0.6 ms in a scroll).
  - Native line tables (not in the plan, added after a measurement, see below).
- 2026-12-01: Baseline before the change (heuristic measure, 10,000 rich rows): 0.07 ms static, 0.11 ms scroll. With a costly measure (2 µs) 0.45 ms, and 4.2 ms for a tall viewport (2,000 words in view) because the 1,024-entry measure cache thrashes.
- 2026-12-01: Implemented `rich_text.Cache` and `Entry`, `Content.initEntry`, `Ui.makeRich`, `Runtime.richTextCache`. Added `bench/rich_list.zig` to `zig build bench` and 20 tests (cache equals a fresh layout, invalidation by text, run, style, link, base style and width, eviction, byte limit, collision, selection, widths, no use after free while rows leave, hit test and selection through the runtime).
- 2026-12-01: Numbers (median, ms; busy machine, `ReleaseFast`, in `docs/performance.md`):
  - heuristic measure: static 0.070 to 0.021, scroll 0.096 to 0.040.
  - costly measure: static 0.45 to 0.021, scroll 0.70 to 0.18, streaming 0.44 to 0.07.
  - costly measure, tall viewport: static 4.2 to 0.037, scroll 5.4 to 0.21.
  - All cases are under the 4 ms target of section 6.2. The minimum of the cached cases is 0.02 to 0.04 ms.
- 2026-12-01: Native layouts. A test of 176 fragments drawn into an image: Cairo 2.92 ms before, 0.78 ms after a table of Pango layouts. A C test with Core Text: 3.84 ms to 1.34 ms. So the tables are worth it. Added direct mapped tables of 1,024 lines to `cairo/draw.c`, `quartz/draw.c` and `direct2d/direct2d.cpp`. The key holds the text, font and spacing, not the color.
- 2026-12-01: `zig build test` passes, also with `-Dplatform=gtk`. The Windows cross-compile (`zig build examples -Dtarget=x86_64-windows`) passes.
- 2026-12-01: Codex review (gpt-6.1-terra) found two points. Both fixed.
  - Fixed (high): the Cairo and Quartz tables were process-global, so two drawing threads could race on a slot. The tables are `_Thread_local` now.
  - Fixed (medium): the tables kept text after the renderer was destroyed, with no limit on the text size. A line of more than 2,048 bytes is not kept now (drawn without the table), so the tables hold at most about 2 MB for each thread.
  - Rejected: none.
- 2026-12-01: Merged into `trunk`. All checks pass after the merge. Orchestrator answers: the platforms clear the cache on a font, scale or theme change (follow-up); no revision field until a profile shows the hash costs too much.

## Follow-ups

- Direct2D: the line table runs only in the Windows cross-compile. Run `test-windows` on a Windows machine, and measure the draw cost there.
- `Ui.text` (not in a selection scope) still makes a plain `text.Content` with no paragraph cache. Plain text is measured by the text content as before.
- A caller revision (for example the version of a message) could skip the hash of the pieces. The hash costs O(bytes) for each paragraph in each frame.
- The layout of a paragraph is made for two widths in a frame (the measure pass and the final box). Look for a way to make one layout.
- The cache does not see a change of the text context (a font change). The app calls `Runtime.richTextCache().clear()`. A hook in the platforms could do it.
- The row cache of the grid (`layout.grid.Cache`) could use the same LRU limits.
- The platforms clear the rich text cache automatically on a font, scale or theme change (orchestrator decision; the app must not need to call `richTextCache().clear()`).
