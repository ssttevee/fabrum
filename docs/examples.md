# Examples

For small worked recipes organized by task, see the
[usage guides](guides/README.md).

## In this repository

`examples/` holds small complete programs. `zig build examples` builds them
into `zig-out/bin`, `zig build run-<name>` runs one, and `zig build test`
runs their tests on every platform, so they can't rot.

| Example | Platforms | What it shows |
|---|---|---|
| [`counter.zig`](../examples/counter.zig) (`run-counter`) | `native`, `gtk` | A stateful component with native push buttons from `app.widgets` around drawn text; `appkit.App`, `gtk.App` and `win32.App` chosen by `app.platform.kind`; tests with `app.testing.Harness` driving the native widgets in the fake tree, and the same component with drawn widgets. |
| [`counter_web.zig`](../examples/counter_web.zig), [`form_web.zig`](../examples/form_web.zig), [`long_list_web.zig`](../examples/long_list_web.zig), [`transcript_web.zig`](../examples/transcript_web.zig), [`phone_web.zig`](../examples/phone_web.zig) (`zig build web`) | `web` | The web platform (see [platforms](platforms.md#the-web-platform)): the counter with DOM buttons; a settings form with one of every control, in a scrolling `<div>`, and a drawn dialog that covers the controls and takes the clicks; a virtual list of 10,000 rows in a native scroll view; a chat transcript of selectable rich text (bold names, code spans, links) that streams into its last message, as DOM text; a small chat client for a phone with drawn text editors that use the on-screen keyboard and the safe area. Each is a root file that exports the app; `zig build web` installs each into `zig-out/web/<name>/`. |
| [`grid.zig`](../examples/grid.zig) (`run-grid`), [`grid_web.zig`](../examples/grid_web.zig) | `native`, `gtk`, `web` | `Ui.grid`: a terminal-style screen with colors, attributes, wide characters and box drawing, a log that scrolls, a typed line (raw keys) and one row that changes at 60 Hz. It reports the columns and rows that fit. |
| [`fetch_web.zig`](../examples/fetch_web.zig) (`zig build web`) | `web` | Async imports (see [platforms](platforms.md#async-imports-on-the-web)): a `fetch` of a JSON file that the page serves, a 404 failure, a cancel button, and the app's own JS import with a post from the page. |
| [`stream.zig`](../examples/stream.zig) (`run-stream`), [`stream_web.zig`](../examples/stream_web.zig) (`zig build web`) | `native`, `gtk`, `web` | Streams (see [platforms](platforms.md#streams-on-the-web)): a timer source gives lines, one start and many items. A burst of 1,000 lines shows back pressure and order. A stop button cancels the stream. The source is a task thread natively and a page function on the web. |
| [`windows.zig`](../examples/windows.zig) (`run-windows`) | `native`, `gtk` | Multiple windows showing one shared document, independent component state, dynamic window creation and application-owned services. |
| [`overlay.zig`](../examples/overlay.zig) (`run-overlay`) | `native`, `gtk` | Full AppKit/Win32 floating, nonactivating, click-through overlay; explicit GTK borderless transparent badge variant; a separate controller shows and hides the badge. |
| [`tasks.zig`](../examples/tasks.zig) (`run-tasks`) | any | Commands, keyed cancellation, declared tasks, arena-backed borrowed results and deterministic harness completion. |
| [`headless.zig`](../examples/headless.zig) (`run-headless`) | any | The `none` host contract: a program that owns the clock, feeds pointer input to `Runtime.mouse`, runs frames when `nextFrame` says, and takes `commands`, `damage` and `refresh` out; it prints them instead of drawing. Drawn widgets, `Capabilities` for a touch screen, a test that checks the damage and the idle state. |
| [`layout_only.zig`](../examples/layout_only.zig) (`run-layout-only`) | any | `fabrum.layout` without `fabrum.app`: a `Context`, fixed and growing sizing in a column, alignment, a text that wraps at the width a growing panel gives it, boxes read back by ID, and the render commands. |

The repository's own tests are examples too: `src/app/hybrid_test.zig` is a
form of native controls, drawn chips, a menu item, an alert and a drawn modal
dialog, driven through the harness; `src/app/host_test.zig` drives the
runtime as a `none` host, checking which input it takes and which it lets
through; `src/app/input_test.zig` covers focus, keys, shortcuts, scrolling
and text fields.

## The Kitchen

[fabrum-kitchen](https://github.com/ssttevee/fabrum-kitchen) is a port of
Gio's Kitchen demo: one screen with every widget. It has two versions of the
screen, `kitchen.Hybrid` (the platform's controls laid out by fabrum, with
drawn content between and over them) and `kitchen.Kitchen` (everything
drawn), and three programs:

- `kitchen` (`src/main.zig`): the hybrid screen in an AppKit window, with
  `--drawn` for the drawn one. Debug builds take a script in
  `KITCHEN_SCRIPT` that clicks, types, slides, tabs, opens menus, answers
  dialogs and takes snapshots in process, through `appkit.automation`.
- `kitchen-gtk` (`src/main_gtk.zig`): the hybrid screen on GTK 4, with the
  same script.
- `kitchen-none` (`src/none.zig`): the Kitchen hosted by its own code on the
  `none` platform, drawn by z2d or ThorVG (`-Drenderer`), in two modes: an
  RGBA overlay over a background image, where clicks between widgets pass
  through, and an opaque `gray8` e-ink panel with an e-reader's capabilities
  and services. It plays a script of input, redraws only the damage,
  checks every step against a full redraw, writes PNGs and times the
  renderer. It cross-compiles, as it links no UI library.

Its `build.zig` shows how an app passes `-Dplatform` on to fabrum, and how
`kitchen-none` gives the renderer package the app's fabrum
(`renderer_mod.addImport("fabrum", fabrum_none)`).

## An external platform

[fabrum-platform-inkview](https://github.com/ssttevee/fabrum-platform-inkview)
hosts the runtime on PocketBook e-readers. Its `src/example/ReaderShell.zig`
is a reader's first screen (a list, a search field that opens the system
keyboard, a menu, a settings page), with its `main.zig` calling
`inkview.run(ReaderShell, ...)`. Its `host.zig` is a complete `none` host
driven by a toolkit's event loop; see [platforms.md](platforms.md).
