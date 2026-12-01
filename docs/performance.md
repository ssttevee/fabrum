# Performance

This page gives the cost of a frame and the method to measure it. Run the
benchmark again after a change to the layout or to the runtime.

## Method

`zig build bench` builds `bench/long_list.zig` and runs it. The step is not
part of `zig build test`.

- The build is always `ReleaseFast`, whatever `-Doptimize` says.
- A headless runtime (`fabrum.app.Runtime`) with a viewport of 736 x 900.
- The runtime uses the default `Options.context` and the heuristic text
  measure (`layout.text.HeuristicContent`). No font and no renderer is used.
- Each row is a box with two texts. Both texts wrap.
- The row counts are 100, 500, 2,000 and 10,000.
- Three frames warm the caches. Then the program runs 20 or more frames,
  about 2,000,000 divided by the row count.
- The state does not change between the frames of the `static` case.
- In the `streaming` case, the text of the last row gets one byte longer
  at each frame.
- The program measures `frame` plus `damage` for each frame with
  `std.Io.Clock.awake`. It prints the average, the median and the minimum,
  and the number of render commands of the last frame.

Run `zig build bench -Dplatform=none -Dphase_timings=true` to add a table of
the average time of each phase (see [phase-timings.md](phase-timings.md)).

Read the median or the minimum, not the average. Other work on the machine
adds time to single frames. This raises the average and leaves the median
almost unchanged.

## Machine

- Apple M1 Pro, 10 cores, 32 GB, macOS.
- Zig 0.17.0, `-Dplatform=none`.
- The machine was busy: other builds ran at the same time (a load average
  of 90 to 120). Times can differ by a few percent between runs.

## Frame cost of long lists

Times are the median of `frame` plus `damage`, in ms. "Before" is the
commit before FW-002. It could not run 500 or more rows with the default
config, so the "before" run set `units`, `breadth` and `max_breadth` for the
row count. The "after" run uses the default config.

| Case | Rows | Before (ms) | After (ms) | Render commands |
|---|---:|---:|---:|---:|
| static | 100 | 0.075 | 0.075 | 300 |
| static | 500 | 0.387 | 0.386 | 1,500 |
| static | 2,000 | 1.572 | 1.566 | 6,000 |
| static | 10,000 | 8.51 | 8.55 | 30,000 |
| streaming | 100 | 0.135 | 0.129 | 300 |
| streaming | 500 | 0.397 | 0.398 | 1,500 |
| streaming | 2,000 | 1.582 | 1.593 | 6,000 |
| streaming | 10,000 | 8.85 | 8.64 | 30,000 |

The cost grows in line with the row count: about 0.85 µs for each unit.
The change to the layout storage did not change the cost at 100 rows.
With the default config, "before" fails at 257 children in one container.
"After" lays out 10,000 rows.

The `streaming` case at 100 rows has a higher median than `static`. The
streamed text grows by one byte at each frame, up to 20 KB, and a long text
costs more to measure.

## Frame cost of a virtual list

`bench/virtual_list.zig` (also run by `zig build bench`) shows 10,000 rows
in `app.widgets.list`. Each row is a box with a wrapped text of 1 to 6
lines. The viewport is 736 x 900 and `overscan` is 400. Four cases:

- `bottom_static`: the list sticks to the bottom and nothing changes.
- `bottom_streaming`: at the bottom, the last row grows by one word every
  33 ms (30 Hz).
- `middle_static`: the view is in the middle, nothing changes.
- `middle_append`: the view is in the middle and one row is added at the
  end in each frame.

Times are the median and the minimum of `frame` plus `damage`, in ms, over
300 frames. The machine was busy (see above).

| Case | Median (ms) | Min (ms) | Render commands |
|---|---:|---:|---:|
| bottom_static | 0.022 | 0.022 | 49 |
| bottom_streaming | 0.023 | 0.022 | 39 |
| middle_static | 0.028 | 0.027 | 57 |
| middle_append | 0.370 | 0.351 | 57 |

The target was under 4 ms. The frame does not grow with the row count:
the list declares about 50 units. The static plain column of 10,000 rows
takes 8.5 ms. `middle_append` costs more because a change of `count`
makes the list call `key` for each of the 10,000 rows and build the sums
again. The three cases without a change of `count` stay near 0.02 to
0.03 ms.

## Frame cost of the accessibility tree

`bench/accessibility.zig` (also run by `zig build bench`) measures `frame`
plus `damage` with `Runtime.setAccessibility` off and on, for two views:

- a virtual list of 10,000 rows, each with two texts (as `bench/virtual_list.zig`)
- a form of 8 sections of drawn widgets (a heading, a checkbox, a slider, a
  button and two texts each)

The viewport is 736 x 900. Times are the median and the minimum over 300
frames, in ms. Nothing changes between the frames, so the tree has no diff
to send. The cost of a frame that changes the tree is the same, plus the
copy of the changed nodes by the platform.

| View | Tree | Median (ms) | Min (ms) | Nodes |
|---|---|---:|---:|---:|
| virtual list, 10,000 rows | off | 0.022 | 0.021 | 0 |
| virtual list, 10,000 rows | on | 0.030 | 0.029 | 85 |
| form of drawn widgets | off | 0.019 | 0.019 | 0 |
| form of drawn widgets | on | 0.023 | 0.023 | 41 |

The tree adds about 0.1 µs for each node, that is 0.004 ms for the form
and 0.008 ms for the list. The cost follows the declared nodes, not the
row count. With the tree off, a frame pays only for a flag test in each `Ui`
call.

## Frame cost of a grid

`bench/grid.zig` (also run by `zig build bench`) shows a grid of 200 x 60
cells (`Ui.grid`) in a viewport of 1700 x 900, with the heuristic text
measure. One row changes in each frame, as a progress line does at 60 Hz.
There are 600 frames. Times are `frame` plus `damage`. A render command is
one row.

| Case | Median (ms) | Min (ms) | Render commands | Rows read | Rows laid out | Damage regions | Damaged area |
|---|---:|---:|---:|---:|---:|---:|---:|
| row fingerprints | 0.008 | 0.008 | 63 | 1 | 1 | 1 | 2.1 % |
| no fingerprints | 0.304 | 0.286 | 63 | 60 | 1 | 1 | 2.1 % |

With row fingerprints, the grid reads and lays out only the changed row.
The frame costs about as much as a frame with one text. Without them, the
grid reads and hashes all 60 rows in each frame, but lays out only the row
that changed. In both cases `Damage` reports one region, the changed row
(2 % of the grid with the margin), and the renderer draws only the commands
that touch it. The numbers do not include a renderer: they are the cost of
the layout and the damage.

## Where the time goes

Average time of each phase for each frame, in ms, "after" run, busy machine.
`frame` includes the other phases.

| Case | Rows | frame | views | layout | commands | reconcile | damage |
|---|---:|---:|---:|---:|---:|---:|---:|
| static | 100 | 0.078 | 0.010 | 0.063 | 0.004 | 0.000 | 0.002 |
| static | 500 | 0.508 | 0.066 | 0.399 | 0.035 | 0.008 | 0.008 |
| static | 2,000 | 2.258 | 0.332 | 1.812 | 0.093 | 0.020 | 0.027 |
| static | 10,000 | 11.894 | 1.525 | 9.706 | 0.436 | 0.226 | 0.109 |
| streaming | 10,000 | 12.403 | 1.324 | 10.098 | 0.655 | 0.325 | 0.301 |

About 80 % of the frame is `layout`, which includes the measure of the text.
The views take about 13 %. A frame does not skip the layout when nothing
changed: each frame runs the views again and lays out the whole tree.

## Limits that stay

- The depth of the tree is fixed by `Context.Config.depth`.
- Growth allocates on the first frame that needs more room. Make room for
  the usual size with `Options.context` if the first frame must not allocate.
- A plain column declares every row as a unit. Use the virtual list
  (`app.widgets.list`) for more than a few hundred rows.
- A virtual list keeps one number for each row, and calls `key` for each
  row when `count` or `revision` changes. It is not free for millions of rows.
