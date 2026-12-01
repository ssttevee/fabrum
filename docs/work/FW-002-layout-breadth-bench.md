# FW-002: Layout breadth without a hard limit, and a benchmark

- **Status:** Planned
- **Depends on:** none
- **Branch:** `fw/002-layout-breadth-bench`

## Goal

Remove the hard limit of 256 children for each container, and measure the frame cost of long lists.

## Scope

- Make the scratch buffers of `layout.Context` that depend on `max_breadth` grow on demand, or make the limit per container, so that 10,000 children in one container work.
- Keep `error.LayoutCapacity` for allocation failure or an explicit cap. Keep the fast path fast.
- Add `zig build bench`: a headless runtime with 100, 2,000 and 10,000 rows (a box with two wrapped texts each), `ReleaseFast`, warm caches; print the average time of `frame` plus `damage` and the command count.
- Write `docs/performance.md` with the method and the numbers. Update `docs/layout.md` and `docs/guides/layout.md` for the new limit.

## Acceptance criteria

- A test lays out 10,000 children in one container.
- `zig build bench` runs and prints the table.
- `zig build test` passes. No measurable slowdown at 100 rows (compare before and after in the log).

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
