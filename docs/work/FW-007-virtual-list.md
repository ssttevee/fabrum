# FW-007: Virtual list

- **Status:** Merged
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
- 2026-12-01: Plan from a Codex child (gpt-6.1-terra). The state, the anchor
  and the stick flag are in `src/app/list.zig`. Decisions:
  - **API.** `widgets.list(ui, key, .{ .count, .context, .key, .row, .estimate,
    .overscan, .stick_to_bottom, .revision, .sizing })`. It differs from the
    roadmap in two places. Zig has no closures, so `key` and `row` take
    `context` as the first argument. `revision` tells the list that rows moved
    when `count` did not change. `Update.scrollToIndex` and `Ui.listInfo` are
    as planned. `drawn.list` always uses a drawn scroll view.
  - **No second layout pass.** The Codex plan proposed a bounded relayout. The
    list shifts the laid-out units instead (`Context.shiftChildren`), because
    the offset only moves the positions. A frame lays out once. A second frame
    runs only if the declared rows do not cover the view.
  - **Sums.** One `f64` array of sums for each list. A height change adds a
    delta to the sums after the row (10,000 additions at most). It is simpler
    than a Fenwick tree and fast enough: 3 µs for 10,000 rows.
  - **Key checks.** The list checks the keys of the declared rows in every
    frame, and all keys when `count`, `revision` or `estimate` changes. A key
    change far from the view is not found without `revision`. The Codex plan
    said the same: it cannot be both automatic and below O(n).
  - **Native offset.** `Reconciler.setScroll` writes the offset and marks
    the record. After `setContentSize`, `finish` calls the new optional
    `Backend.scrollTo` (AppKit, GTK, Win32 and the fake tree have it). A
    user scroll is an offset that differs from the last offset the list set
    by more than 0.5 points. The echo event of the platform equals that offset.
  - **Row components.** A row that is a component works (`ui.child` in `row`).
    Its state is lost when the row leaves the declared rows. Retention of
    instances is not built (see Follow-ups). It is documented in the guide.
  - **Platform timers.** The AppKit and GTK hosts do not run a frame for
    `ui.every` or `ui.animate` (they look at `needsFrame` only). The example
    streams from a task that posts a tick, which does wake them.
- 2026-12-01: Done. Files: `src/app/list.zig`, `src/app/list_test.zig`,
  `bench/virtual_list.zig`, `examples/long_list.zig`, the guide
  `docs/guides/virtual-lists.md`, `docs/app.md` "Long lists",
  `docs/performance.md`.
- Tests (`zig build test`, also `-Dplatform=gtk`): 13 list tests with the
  harness, drawn and native. They cover: only the near rows are declared;
  the wheel; a row above the view that grows; rows added above; a row key that
  moves (`revision`); stick to bottom, its release and its return; native
  user scroll and the push to the platform; `scrollToIndex` start, center,
  end, past the end and with rows of other heights; count to 0 and back; the
  list swept when it is no longer declared; a row that is a component and its
  lost state; a list in a row. The example has a test for the stream.
  Windows cross-compile (`-Dtarget=x86_64-windows-gnu -Dplatform=native
  zig build examples`) passes.
- Benchmark (`zig build bench -Dplatform=none`, ReleaseFast, busy machine),
  10,000 rows, viewport 736 x 900, median / min of `frame` + `damage`:
  - bottom_static 0.022 / 0.022 ms
  - bottom_streaming (30 Hz, last row grows) 0.023 / 0.022 ms
  - middle_static 0.028 / 0.027 ms
  - middle_append (a row added each frame) 0.370 / 0.351 ms
  The target was under 4 ms. All cases meet it. The numbers are in
  `docs/performance.md`.
- Manual check on AppKit (native `NSScrollView`): `zig build examples` and
  `FABRUM_LONG_LIST_SNAPSHOT=<png> ./zig-out/bin/long-list`. The app ran 3
  seconds with the stream, wrote the snapshot and quit. The snapshot shows
  the last rows (9994 to 10000) with the newest row at the bottom and
  growing. Not checked by eye: a drag of the scroll bar and momentum scroll
  while the stream runs (no screen access). That check is open.
- Review by a Codex child (gpt-6.1-terra). Two findings, both real, both
  fixed (the second is a copy of the first problem for nested lists):
  - A list in a row could grow `Core.lists` and invalidate the outer
    state pointer. Fixed: the outer list gets its state again after the
    rows.
  - The outer list measured the rows of a list in its rows. Fixed: each
    `RowRef` has an owner. A regression test covers an inner list with more
    rows than the outer list.
  - Rejected findings: none.
- 2026-12-01: Merged into `trunk`. The timer gap on AppKit and GTK and the cut word in the snapshot went to FW-019. `Backend.scrollTo` for the web went to FW-005.

## Follow-ups

- Keep the component instances of rows that left the view (state of a row
  survives scroll), if a user needs it.
- AppKit and GTK hosts do not honor `Runtime.nextFrame` (timers, `animate`,
  `frameAt`). Win32 does. This is a platform gap, found here.
- Manual check of a scroll bar drag and of momentum scroll on AppKit while the
  last row streams. A native scroll view that is pushed to an offset while the
  user drags could fight the user; no case was seen.
- GTK and Win32 manual checks of the list (only compiled and tested with the
  fake tree).
- Height invalidation for rows that change off screen: the list learns the new
  height only when the row comes into view.
- Selection across rows (FW-009) and accessibility (FW-014) read `ListInfo` and
  the row keys; there is no public call for the key of row `i` yet.
- Web: the logic is in the runtime. The web scroll view needs `Backend.scrollTo`.
- The snapshot of the example shows a wrapped word cut at the right edge of
  the text ("streamed" shows as "streamec"). Look at the native scroll view
  width against the width of the rows.
