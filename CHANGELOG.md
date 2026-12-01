# Change log

This file lists the notable changes of fabrum. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). The versions follow
[Semantic Versioning](https://semver.org/). Before 1.0, a minor version can
break the API.

The details of each change are in the work item files in
[docs/work](docs/work/README.md).

## [0.1.0] - Unreleased

The orchestrator sets the date when it makes the tag `v0.1.0`.

This is the first tagged version. The release has five main parts: the web
platform, rich text, long lists, validated platforms and accessibility.

### Breaking changes for apps and packages

- `layout.Context.Config.max_breadth` has the type `?usize`. The default is
  `null`, which means no limit. A number is now an explicit cap that gives
  `error.LayoutCapacity`. The `breadth` field and the `*Breadth` functions are
  only hints. The old limit of 256 children for each container is gone.
- `layout.RenderCommand` has a new `rich_text` variant. A renderer that
  switches over all commands must draw it. The built-in renderers do.
- `app.native.Spec` has a new `rich_text` variant. A platform package that
  switches over all specs must handle it. A backend gets it only when
  `Backend.VTable.dom_text` is true.
- `app.native.Backend.VTable` has new optional entries: `scrollTo`,
  `scrollerWidth` and `dom_text`. An old backend keeps working, because
  each entry has a default.
- `layout.text.Style` has a new field, `italic`. The text measure cache
  includes it. A text context that keeps its own cache must include it too.
- `layout.Surface` has a new `canvas2d` variant. A renderer that switches over
  all surface kinds must handle it.
- `-Dplatform=native` on `wasm32-freestanding` now selects the `web`
  platform. Before this, it was a compile error. A program that used the
  `none` platform on wasm does not change.
- Inside a selection scope (`ui.open(key, .{ .selectable = true })`),
  `ui.text` and `ui.print` make rich text paragraphs. `app.testing.findText`
  finds them as before.
- On the web, `start(url, options)` has new options: `controls`
  (`false` draws every widget on the canvas), `inlineText` (`false` turns off
  the hidden text mirror), `base` (the base of the page URL) and `imports`
  (the app's own JS imports). Inline text and DOM controls are on by default.
  The name `fabrum` is reserved for imports.

### Added

#### Web platform

- The `web` platform: `native` on wasm32-freestanding, or `-Dplatform=web`.
  The JS host `fabrum.js` is an ES module with no bundler and no npm
  dependency. It runs frames only when the runtime asks for one. The wasm
  module needs no special HTTP headers.
- `fabrum.render.Canvas2D`: drawn content on `<canvas>` layers with one
  command buffer for each layer.
- DOM controls for the common widget set, with controlled values, IME
  composition, one focus chain and stacking in `Scene` order. A container
  with 480,000 points of content uses canvas tiles.
- Rich text and plain text in selection scopes as DOM text: browser
  selection, find in page, copy and screen readers.
- Services: clipboard, `message`, `confirm`, popup menus, declared alerts as
  `<dialog>`, file chooser, `openFileData` (the name and the bytes of the
  file), close request, and the page URL with history under a path prefix.
- A PWA template (manifest, service worker, icons) and `zig build web`. The
  output works under any path prefix. The site is live at
  <https://ssttevee.github.io/fabrum/>.
- Inline text entry for drawn editors through a hidden text mirror: IME,
  autocorrect and the on-screen keyboard. `ui.safeArea()` and the
  `visualViewport` follow for the keyboard.
- Async imports (`Update.runImport`, `Ui.taskImport`) with a native thread
  back end and a page promise back end, and the app's own JS imports with
  `fabrum.post` and `interop.onPost`.
- Stream imports (`Update.runStream`, `Update.streamSend`, `Ui.taskStream`,
  `app.StreamEvent`, `app.StreamBudget`, `app.Stream`) with a budget for back
  pressure.
- Web examples: `counter`, `form`, `long_list`, `transcript`, `phone`,
  `services`, `fetch`, `grid` and `stream`.
- Browser tests in Chromium, Firefox and WebKit (`zig build test-web`), Node
  tests on a fake DOM (`zig build test-web-node`), a CI job and a GitHub Pages
  workflow.

#### Text

- `layout.RichText`: one paragraph with inline runs (family, weight, italic,
  size, color, background, underline, strikethrough, link). fabrum breaks the
  lines itself across runs. Queries: `hitTest`, `caretRect`,
  `selectionRects` and `linkAt`.
- `ui.richText`, `on_link` and a hand cursor over links. Quartz, Cairo,
  Direct2D and Canvas2D draw the `rich_text` command.
- A paragraph cache in the runtime (`Runtime.richTextCache`) and tables of
  native text layouts in the Cairo, Quartz and Direct2D renderers.
- Selection and copy of drawn text across blocks and list rows: mouse drag,
  double and triple click, Shift+click, select all, copy, auto-scroll while a
  drag leaves the container. `copy_text` gives the source text of a paragraph
  or a row. `Theme.selection` sets the color.
- Inline text entry on touch devices: a long press selects a word.
- `ui.grid` and `layout.grid`: a terminal-style cell grid with colors,
  attributes, wide characters, box drawing, a cursor, row damage and a raw
  key mode (`Focus.raw`). All built-in renderers draw it.

#### Lists and layout

- `widgets.list` and `drawn.list`: a virtual list with variable row heights,
  an anchor, stick to bottom, `Update.scrollToIndex` and `Ui.listInfo`. It
  works in drawn and native scroll views. A frame with 10,000 rows costs
  under 0.4 ms headless.
- `Backend.scrollTo` for native scroll views.
- `zig build bench` and [docs/performance.md](docs/performance.md): the
  frame cost of long lists, rich text lists, grids and accessibility.

#### Platforms

- GTK 4 is validated on Linux, on X11 and on Wayland (sway and Weston), with
  HiDPI, an ibus pre-edit and AT-SPI. The checks are in
  `tools/linux/validate.sh`.
- Win32: a native switch, search field and spinner look, per-monitor DPI,
  `IMR_QUERYCHARPOSITION` for the candidate window, and a parity table.
- AppKit: keys, typed text, IME composition (`NSTextInputClient`) and the Edit
  menu for drawn content.
- AppKit and GTK run a frame when the runtime asks for one in the future, so
  `ui.every`, `ui.after`, `ui.frameAt` and `ui.animate` work in a window.
- `Backend.VTable.scrollerWidth`: the classic scroller of AppKit.

#### Accessibility

- Semantics for drawn content (`role`, `label`, `value`, state and actions),
  an accessibility tree with diffs (`app.a11y`), and `Harness` queries
  (`findRole`, `expectRole`, `findLabel`, `a11yTree`, `a11yDiff`,
  `a11yAction`). Drawn widgets and the virtual list set their own semantics.
- A web bridge (an ARIA mirror of the tree) and an AppKit bridge
  (`NSAccessibilityElement`). Tab leaves the app at the ends of the focus
  chain.
- A GTK bridge (AT-SPI through a widget for each drawn node, with roles,
  names, values, text, actions and focus) and a Win32 bridge (a UI Automation
  provider with Invoke, Toggle, Value, RangeValue, SelectionItem,
  ExpandCollapse and ScrollItem). `WindowAutomation` has
  `accessibilityEnable`, `accessibilityDump` and `accessibilityPerform` on GTK.

#### Process

- CI on Linux, macOS, Windows and the web. A Linux container with GTK 4, Xvfb,
  Weston, sway, ibus and AT-SPI tools (`tools/linux/run.sh`).
- Windows desktop tests in CI, as separate `test-win32-*` build steps.
- A release checklist for manual checks:
  [docs/release-checklist.md](docs/release-checklist.md).
- New guides: virtual lists, accessibility, and custom content. New design
  note: [docs/networking.md](docs/networking.md).

### Changed

- The layout buffers grow on demand. A container with 10,000 children works
  with the default config. The cost at 100 rows did not change.
- The `long_list` example streams with `ui.every`.
- The measure cache holds 4,096 entries (it held 1,024) and drops the oldest
  eighth at once.
- On AppKit, the key path for drawn content changed. Tab, Space and Return
  have no special code in the canvas view: `Runtime.key` handles them.
- GTK builds read `pkg-config` flags at configure time (`linkPkgConfig`), so
  an unknown flag in a `.pc` file does not stop the Zig build.
- The platform table, the guides and the README describe the state after
  these changes.

### Fixed

- GTK: a press on empty space did not reach drawn content. Tab skipped native
  text fields and spin buttons. A wrapping label overflowed a short frame.
  Keypad Tab moved backward. A drawn text input got no keys and no input
  method.
- GTK on `x86_64`: Zig stopped at `-mfpmath=sse` in `gtk4.pc`.
- Win32: `WM_DPICHANGED` did not move the native controls. Focus went to the
  clear button of a search field. The clear button could go stale after an IME
  commit.
- AppKit: the classic scroller cut the right 15 points of a wrapped line in a
  native scroll view. The layout did not follow a change of the scroller
  style.
- Web: a zero-size host asked for frames for ever. A wheel event blocked the
  page scroll for any painted element. Shift+Tab into the host focused the
  first element. Borders with different widths drew overlaps. A dialog request
  made a loop through `blur`. A request that failed in `dispatch` left the
  app waiting. A fast Backspace after typing was dropped. A selection in a
  message that streamed could collapse.
- Streams: `Core.requeue` discarded messages while it held the queue lock,
  which could deadlock with a producer.
- Rich text: a drag away from a link and back could fire `on_link`. Long runs
  of spaces overflowed the box with `Wrap.characters`. `link_style.background`
  was ignored.
- Grid: a cached row kept a borrowed font family pointer.

## Before 0.1

fabrum had no versions before 0.1.0, and `build.zig.zon` said `0.0.0`. The
earlier work built the layout engine, the app runtime, the AppKit, GTK 4,
Win32 and `none` platforms, the Quartz and Cairo renderers, multiple windows,
overlay windows, text editing, background tasks and the first guides. The
history is in `git log`.

[0.1.0]: https://github.com/ssttevee/fabrum/releases/tag/v0.1.0
