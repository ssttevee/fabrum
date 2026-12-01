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

## Frame cost of a virtual list of rich text

`bench/rich_list.zig` (also run by `zig build bench`) shows 10,000 rows in
`app.widgets.list`. Each row is a rich text paragraph (`ui.richText`) of 8 to
62 words, 1 to 6 lines, with a code span and a link. All the words are
different (40,000 words). The viewport is 736 wide and `overscan` is 400.
Four cases, as for the plain virtual list:

- `bottom_static`: at the bottom, nothing changes.
- `bottom_streaming`: at the bottom, the last row gets one word in each
  frame, as a stream at 30 Hz does.
- `middle_static`: in the middle, nothing changes.
- `middle_scroll`: in the middle, the view scrolls 120 points in each frame.
  About 1.6 new rows come into view in each frame.

Each case runs with these setups:

- `heuristic`: the measure is a formula. No real text engine is behind it.
- `costly`: the measure costs about 2 µs for each string and 2 µs for each
  ascent, behind `CachedContext`. A native text engine costs this much or
  more (FW-004 measured 20 µs for a word in a debug build).
- `no paragraph cache` is the "before" state: `richTextCache().max_text = 0`
  turns the cache off, and each frame joins, measures and lays out every
  visible paragraph. `paragraph cache` is the "after" state.
- `1,024 measures` is the old size of the measure cache, `4,096` the new one.
- `tall` is a viewport of 736 x 2400 (about 60 rows and 2,000 words), as a
  tall window or a screen with a high scale shows.

Times are the median and the minimum of `frame` plus `damage`, in ms, over
300 frames (100 without the paragraph cache). The machine was busy (see
above). Render commands are the commands of the last frame. The counters
(hits, misses, layouts) are for all the frames of the case.

| Setup | Case | Median (ms) | Min (ms) | Hits | Misses | Layouts |
|---|---|---:|---:|---:|---:|---:|
| heuristic, no paragraph cache | bottom_static | 0.070 | 0.069 | 0 | 0 | 0 |
| heuristic, no paragraph cache | bottom_streaming | 0.067 | 0.063 | 0 | 0 | 0 |
| heuristic, no paragraph cache | middle_static | 0.085 | 0.085 | 0 | 0 | 0 |
| heuristic, no paragraph cache | middle_scroll | 0.096 | 0.085 | 0 | 0 | 0 |
| heuristic, paragraph cache | bottom_static | 0.021 | 0.020 | 6,300 | 0 | 0 |
| heuristic, paragraph cache | bottom_streaming | 0.041 | 0.026 | 4,983 | 300 | 600 |
| heuristic, paragraph cache | middle_static | 0.022 | 0.021 | 6,600 | 0 | 0 |
| heuristic, paragraph cache | middle_scroll | 0.040 | 0.021 | 6,690 | 480 | 960 |
| costly, no paragraph cache, 1,024 measures | bottom_static | 0.451 | 0.449 | | | |
| costly, no paragraph cache, 1,024 measures | bottom_streaming | 0.436 | 0.417 | | | |
| costly, no paragraph cache, 1,024 measures | middle_static | 0.507 | 0.501 | | | |
| costly, no paragraph cache, 1,024 measures | middle_scroll | 0.696 | 0.449 | | | |
| costly, paragraph cache, 4,096 measures | bottom_static | 0.021 | 0.020 | 6,300 | 0 | 0 |
| costly, paragraph cache, 4,096 measures | bottom_streaming | 0.070 | 0.044 | 4,983 | 300 | 600 |
| costly, paragraph cache, 4,096 measures | middle_static | 0.022 | 0.021 | 6,600 | 0 | 0 |
| costly, paragraph cache, 4,096 measures | middle_scroll | 0.181 | 0.021 | 6,690 | 480 | 960 |
| costly tall, no paragraph cache, 1,024 measures | bottom_static | 4.195 | 4.108 | | | |
| costly tall, no paragraph cache, 1,024 measures | bottom_streaming | 4.287 | 4.083 | | | |
| costly tall, no paragraph cache, 1,024 measures | middle_static | 4.641 | 4.498 | | | |
| costly tall, no paragraph cache, 1,024 measures | middle_scroll | 5.358 | 4.655 | | | |
| costly tall, no paragraph cache, 4,096 measures | bottom_static | 0.842 | 0.837 | | | |
| costly tall, no paragraph cache, 4,096 measures | middle_scroll | 1.142 | 0.917 | | | |
| costly tall, paragraph cache, 1,024 measures | middle_scroll | 0.342 | 0.043 | 12,652 | 477 | 954 |
| costly tall, paragraph cache, 4,096 measures | bottom_static | 0.037 | 0.036 | 11,100 | 0 | 0 |
| costly tall, paragraph cache, 4,096 measures | bottom_streaming | 0.088 | 0.061 | 10,135 | 300 | 600 |
| costly tall, paragraph cache, 4,096 measures | middle_static | 0.045 | 0.044 | 13,500 | 0 | 0 |
| costly tall, paragraph cache, 4,096 measures | middle_scroll | 0.205 | 0.042 | 12,652 | 477 | 954 |

The target was under 4 ms with one row that grows at 30 Hz. All the cases
with the paragraph cache meet it by a wide margin, with a tall viewport too.

What the numbers show:

- With the cache, a frame that changes nothing costs 0.02 ms (0.04 ms for a
  tall viewport), as the plain virtual list does. The cost does not depend on
  the cost of the measure.
- Without the cache, each frame measures every visible paragraph again. With
  a measure of 2 µs a frame costs 0.45 ms. The cost is the number of visible
  words times the cost of a measure that misses the measure cache.
- The old measure cache (1,024 entries) thrashes when a view shows more than
  1,024 different pieces: its least recently used entry is always the one
  that the next frame needs. At 2,000 words in view the frame costs 4.2 ms,
  five times the cost with 4,096 entries (0.84 ms). The paragraph cache
  removes the dependency: with it the measure cache only sees new
  paragraphs, and 1,024 entries cost 0.34 ms in a scroll, 4,096 cost 0.2 ms.
- A scroll frame costs more than the minimum: it brings about 1.6 new
  paragraphs into view, and each one needs its measures (about 40 for a
  paragraph of 30 words). The median of 0.18 ms is about 80 measures.
- The row that grows at 30 Hz costs 0.04 to 0.07 ms: it is a new paragraph
  in each frame, laid out in full. The old versions stay in the cache until
  the LRU rule evicts them.
- With the heuristic measure the saving is smaller (0.07 ms to 0.02 ms),
  because the measure is nearly free. The saving that matters is the
  measure of a native engine.

### Drawing

The numbers above do not include a renderer. A renderer draws every
fragment of a changed region. Cairo, Direct2D and Quartz made a native text
layout for each fragment in each draw. Now each keeps a table of 1,024
shaped lines (the same text, font and spacing). A test that draws 22
paragraphs of 176 fragments into an image, as a scroll does, gave these
times (best of 30, Apple M1 Pro, busy machine):

| Renderer | Before (ms) | After (ms) |
|---|---:|---:|
| Cairo and Pango | 2.92 | 0.78 |
| Core Text (a C test, 176 lines of 45 characters) | 3.84 | 1.34 |

Direct2D could not run on this machine. Its table is built and checked by
the Windows cross-compile only. A scroll moves the same lines, so each frame
of a scroll is made of lines that are in the table.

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
