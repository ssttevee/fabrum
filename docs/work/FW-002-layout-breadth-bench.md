# FW-002: Layout breadth without a hard limit, and a benchmark

- **Status:** Merged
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
- 2026-12-01: A Codex design review gave the plan: store the allocator; one
  open child buffer for each depth; one packed buffer that is rebased on
  growth; grow the scratch on demand. A chunked packed buffer was rejected
  (children must be contiguous). `begin` stays infallible: the root grows on
  its first extra child.
- 2026-12-01: Added `zig build bench` (`bench/long_list.zig`). It builds
  its own `ReleaseFast` copy of the fabrum module.
- 2026-12-01: Changed `layout.Context`. `units`, `breadth`, children, ids and
  the scratch grow on demand. `Config.max_breadth` is now `?usize` (null:
  no limit) and is an explicit cap that gives `error.LayoutCapacity`. Depth
  stays a fixed limit. `breadth` and the `*Breadth` functions are hints.
  The two runtime tests that used `.breadth = 8` as a limit now set
  `.max_breadth = 8`. The runtime needs no special config: 10,000 rows
  work with the default `Options.context`.
- 2026-12-01: Numbers (median of `frame` + `damage`, ms; the machine was
  busy). Before / after at 100, 500, 2,000, 10,000 static rows:
  0.075 / 0.075, 0.387 / 0.386, 1.572 / 1.566, 8.51 / 8.55. There is no
  slowdown at 100 rows. Details are in `docs/performance.md`.
- 2026-12-01: Review by Codex. Accepted:
  - P1: a failed growth left `units.capacity` larger than `ci_buf` and the
    id map. Now `growUnits` allocates all new storage first and commits
    last. A failure-injection test covers this.
  - P2: `reserve` could move units and then fail. Now it checks the fixed
    limits first, grows the buffers that keep units in place next, and grows
    units last.
  No finding was rejected.
- Tests: `zig build test -Dplatform=none` and `zig build test` (native) pass.
  The tests include 10,000 children in one container and 10,000 rows of two
  texts with the default config.

- 2026-12-01: Merged into `trunk`. The orchestrator added `bench` to the package paths in `build.zig.zon`.

## Follow-ups

- FW-007 (virtual list) adds its numbers to `docs/performance.md`.
- The layout runs fully on each frame, also when nothing changed. A later
  item can cache it: about 80 % of the frame is layout.
- `Config.depth` is still a fixed limit.
- `docs/roadmap.md` (section 2 and 6.1) still says `max_breadth` is 256. The
  orchestrator owns that file.
