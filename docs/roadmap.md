# Roadmap to 0.1: web, rich text, long lists and platform parity

Status: design, 2026-12-01. The work items are in [work/README.md](work/README.md).

This document describes the features that fabrum needs before a large
desktop and web client can use it. The target client is a chat-style app:
a sidebar with long lists, a transcript of formatted text that streams in,
a prompt editor, settings forms, and a terminal panel. The client must run
on macOS, Linux and Windows, and in the browser as an installable PWA.

The design follows the hybrid direction of [hybrid-design.md](hybrid-design.md):
fabrum owns the state, the layout and the tree; the platform owns the window,
the event loop and the standard controls.

## 1. Decisions

These decisions are fixed for this roadmap:

1. On the desktop, native controls are more important than pixel parity with
   the web and phone clients.
2. The web is a hard requirement: wasm, an installable PWA, served under a path
   prefix (for example `https://example.github.io/app/`).
3. On the web, fabrum uses **DOM-backed controls**. The web is a "native"
   platform (`app.platform.kind == .web`), not a canvas-only host on `none`.
4. An app can be all Zig. fabrum and its packages must supply, or point to,
   what such an app needs for networking, storage and async work (section 11).
5. Native Android and iOS are a stretch goal. The PWA is the phone client.
6. fabrum gets CI for Linux, macOS and Windows, tagged `0.x` versions and a
   change log.

## 2. Current state (2026-12-01)

| Feature | State | Where |
|---|---|---|
| Web platform | Missing. `native` on wasm resolves to `.web`, which is a compile error. The `none` platform builds for `wasm32-freestanding` (a 155 KB probe ran), but the default `std` log needs a `logFn` override there. | `src/app/platform.zig:112`, `:304` |
| Rich text | Missing. A text unit has one `layout.text.Style`. There is no italic, no inline runs and no hit test for drawn text outside `TextEditor`. | `src/layout/text.zig:35` |
| Selection of drawn text | Missing. A native `label` can be selectable inside one label only. | `docs/app.md`, "The widget set" |
| Long lists | No virtualization. Each row is a unit. Before FW-002, `Config.max_breadth` was 256. FW-002 removed the limit: the buffers grow on demand. A headless frame with 10,000 static rows takes about 8.5 ms (`docs/performance.md`). | `src/layout.zig` |
| GTK 4 on Linux | Implemented, but it ran only on macOS with Homebrew GTK. X11, Wayland, IME, HiDPI and AT-SPI are not verified. | `docs/hybrid-design.md` §21 |
| Win32 | "Initial implementation". Native edits do IME. Drawn fields show preedit. No real installed IME test. Cross-monitor DPI is not verified. The widget set is a subset. | `docs/platforms.md`, "Win32" |
| Canvas or grid content | No general API. Custom content needs code in each renderer. | `docs/guides/custom-content.md` |
| Text entry on touch devices | Modal only: `ctx.systemText` replaces the text. No safe-area or keyboard-resize handling. | `docs/app.md`, "Text editing" |
| Accessibility of drawn content | None. Native controls are accessible through the toolkit. | `docs/hybrid-design.md` §17 |
| CI, versions, change log | None. Version `0.0.0`. | `build.zig.zon` |

## 3. Order of the work

The web platform and the virtual list block the most work, so they start
first. Rich text starts in the first wave too, because selection, the web text
and accessibility of text depend on it.

```
wave 1:  FW-001 CI + Linux container   FW-002 layout breadth + bench
         FW-003 web core               FW-004 rich text layout
wave 2:  FW-005 web DOM controls       FW-006 web services + PWA
         FW-007 virtual list           FW-008 GTK on Linux
wave 3:  FW-009 selection + copy       FW-010 grid content
         FW-011 Win32 parity           FW-012 web rich text
wave 4:  FW-013 touch text entry       FW-014 a11y core, web, AppKit
         FW-015 web tasks + JS interop
wave 5:  FW-016 a11y GTK + Win32       FW-017 release 0.1
```

The waves are a guide. A child starts when its dependencies are merged and a
build slot is free (at most about 4 builds at once).

## 4. The web platform (FW-003, FW-005, FW-006, FW-012, FW-015)

### 4.1 Shape

- Target: `wasm32-freestanding`. The build option `platform = .native` on a
  wasm target selects `.web`. `-Dplatform=web` is an alias.
- fabrum ships a JS host module, `src/app/platform/web/fabrum.js` (an ES
  module, no bundler, no npm dependency). The app page loads it, and it loads
  the app's `.wasm`.
- The wasm module imports a small, fixed set of functions from the `fabrum`
  import namespace. The JS module exports `start(url, options)`.
- `zig build` installs the `.wasm`, `fabrum.js` and an example `index.html`
  into `zig-out/web/<example>/`. All URLs are relative, so the output works
  under any path prefix.
- One wasm thread. No `SharedArrayBuffer`, so no special COOP or COEP headers
  (GitHub Pages cannot set them).

### 4.2 The loop

- JS calls the wasm export `fabrum_frame(now_ms)` from
  `requestAnimationFrame`, only when a frame is due (`Runtime.nextFrame`). JS
  schedules a timer for a frame in the future and stops the loop when the app
  is idle.
- Input events go into the runtime through wasm exports. JS copies strings
  into wasm memory through an exported allocator.
- The runtime does not use `std.Io.Threaded` on the web. The platform supplies
  the clock, the log (to `console`) and the random source through imports.

### 4.3 Drawn content: Canvas2D

- Each canvas layer of a `Scene` (hybrid-design §5) is one `<canvas>`,
  absolutely positioned in the host element, sized in CSS pixels and scaled by
  `devicePixelRatio`.
- A Canvas2D renderer (`fabrum.render.Canvas2D`) draws render commands. The
  Zig side encodes the commands of a layer into one command buffer in wasm
  memory. JS decodes the buffer and calls the Canvas2D API. This gives one
  import call for each layer and frame, not one for each command.
- Text measure: an import calls `measureText` on an offscreen context. Results
  go into the existing measure cache. Fonts are CSS font strings. The system
  UI font is `system-ui`.
- Images: the app gives encoded bytes. JS decodes them with `createImageBitmap`.

### 4.4 DOM controls (FW-005)

- The web `Backend` (the `app.native.Backend` vtable) creates DOM elements:
  `<button>`, `<input type=checkbox>`, a switch (`role=switch`), `<input
  type=range>`, `<input>`, `<textarea>`, `<input type=search>`, `<input
  type=password>`, `<progress>`, `<select>`, radio groups, a number input for
  the stepper, a `<div>` label and a scrolling `<div>` for `scroll_view`.
- `setFrame` sets absolute position and size in CSS pixels. `measure` uses the
  element's natural size from an offscreen measure container.
- Stacking: native elements and canvas layers are siblings in `Scene` order.
  `z-index` follows that order.
- Controlled values follow hybrid-design §4. Between `compositionstart` and
  `compositionend`, `composing` is true and fabrum does not write the value.
- Focus: fabrum's focus chain sets `tabIndex` and calls `focus()`. Browser
  focus events go back to the runtime.
- The theme reads CSS system colors and `prefers-color-scheme`.

### 4.5 Services and PWA (FW-006)

- Clipboard: `navigator.clipboard` (async, so replies come later, as on other
  platforms). A copy from a key event uses the `copy` event when possible.
- Alerts and confirmations: `<dialog>`. Popup menus: a DOM popover. File
  chooser: `<input type=file>`; the reply carries file names and bytes, not
  paths. Directory choosers are not available.
- `quit` and `close` do nothing on the web. `beforeunload` maps to the close
  request.
- PWA: a template `manifest.webmanifest` and a small service worker that
  caches the app files with relative URLs. The example must install and run
  offline under a path prefix.
- Browser tests: Playwright with Chromium, Firefox and WebKit, installed in a
  local directory of the repository (`.tools/`, ignored by git), not globally.
  Android Chrome and iOS Safari get a manual checklist (section 10).

### 4.6 Text on the web (FW-012)

**Decided (Q1): DOM text.** On the web, rich text paragraphs are DOM
elements (a `<div>` with `<span>` runs), measured by the browser. This gives
browser selection, touch selection handles, find in page, copy, and
accessibility. Drawn text (canvas) stays for text inside drawn widgets. The
alternative is canvas text with fabrum's own selection (FW-009), the same as
on the desktop; touch selection handles would then be fabrum's work.

## 5. Rich text (FW-004, FW-009)

### 5.1 Layout

- New content type `layout.RichText`: one paragraph with runs. Each run has a
  byte range and a `RunStyle`: family (or `monospace`), weight, italic, size,
  color, background, underline, strikethrough, and an optional `link: u32`.
- `layout.text.Style` gets `italic: bool`.
- fabrum breaks lines itself, across runs, at UAX #14-like word boundaries
  (the existing word segmentation) with a character fallback. The text
  context measures pieces of one style. Line metrics come from the largest run
  on the line.
- Reason: one algorithm on all renderers, hit tests that match the drawing,
  and headless tests with the heuristic measure. The cost: no kerning or
  ligatures across a style boundary. That is acceptable.
- The renderer gets a `rich_text` render command with positioned glyph runs
  (text slice, style, origin). Each renderer draws runs with its own text
  API: Core Text, Pango, DirectWrite, Canvas2D.
- Queries on the laid-out paragraph: `hitTest(point) -> byte offset`,
  `caretRect(offset)`, `selectionRects(range)`, `linkAt(point)`.

### 5.2 Builder API

```zig
try ui.richText(key, .{ .style = base }, &.{
    .{ .text = "Run " },
    .{ .text = "zig build", .style = .{ .monospace = true, .background = theme.code_bg } },
    .{ .text = " and see ", .style = .{ .italic = true } },
    .{ .text = "the docs", .link = 1 },
});
```

Links call `on_link(link_id)`. The pointer is a hand cursor over a link.

### 5.3 Selection (FW-009)

- A selection scope is a container: `ui.open(key, .{ .selectable = true })`.
  All text and rich text units inside it share one selection.
- A position is `(element key, byte offset)`, not a unit index. Positions stay
  valid when a virtual list removes and adds rows.
- Pointer: drag selects; double click selects a word; triple click selects a
  paragraph; Shift+click extends. Keyboard: select all in the focused scope.
- Copy writes plain text: units joined in document order with newlines between
  blocks. The app can give its own text for a unit (for example the source
  Markdown of a block) through `copy_text`.
- The runtime draws selection rects under the text in the theme's selection
  color.

## 6. Virtual list (FW-002, FW-007)

### 6.1 Layout capacity (FW-002)

- `max_breadth` stops being a hard limit. The scratch buffers grow on demand
  (with an allocator in the context), or the limit becomes per container.
  `error.LayoutCapacity` stays only for allocation failure or for an explicit
  cap.
- A benchmark step, `zig build bench`, measures frame and damage time for
  100, 2,000 and 10,000 rows (warm caches, headless, `ReleaseFast`) and prints
  a table. Its numbers go into `docs/performance.md`.

### 6.2 The list (FW-007)

```zig
try widgets.list(ui, "transcript", .{
    .count = state.messages.items.len,
    .key = rowKey,              // fn (index) -> key
    .estimate = 48,             // points, before a row is measured
    .row = Row.view,            // fn (ui, index) !void
    .stick_to_bottom = true,
    .overscan = 400,            // points above and below the viewport
});
```

- The runtime keeps a height for each row key (measured when the row was
  last laid out) and an estimate for the others. It declares only the rows in
  the viewport plus the overscan, with spacers for the rest.
- An anchor (a row key plus an offset in that row) keeps the view still when
  rows above it change height or when rows are added above it.
- Stick to bottom: when the view is at the end, it stays at the end when rows
  grow or are added. A user scroll up releases it.
- `ctx.scrollToIndex(key, index, .start | .center | .end)`.
- It works in drawn scroll containers and in native scroll views (AppKit,
  GTK, Win32, web).
- Cost target: with 10,000 rows of mixed heights and one row that grows at
  30 Hz, a frame stays under 4 ms headless (`ReleaseFast`, Apple M-series).
  The real numbers go into `docs/performance.md`.

## 7. Linux, Win32 and CI (FW-001, FW-008, FW-011)

- **CI (FW-001).** GitHub Actions, `.github/workflows/ci.yml`:
  - Linux: build, `zig build test`, the GTK build, and the GTK tests under
    `xvfb-run`.
  - macOS: build and `zig build test`.
  - Windows: build and the headless tests. Desktop tests (`test-windows`)
    run when the runner allows a desktop session.
  - Web (after FW-003): the wasm build, and the Playwright tests after FW-006.
  - Zig 0.17.0 from the official tarball, cached.
- **Linux container (FW-001).** A `Dockerfile` in `tools/linux/` with GTK 4,
  Xvfb, Weston (headless back end), ibus and the AT-SPI tools. A script runs
  the GTK tests in it on this Mac. It does not touch other containers.
- **GTK on Linux (FW-008).** Run the GTK platform on X11 (Xvfb) and on
  Wayland (Weston headless), with `GDK_SCALE=2` for HiDPI. Drive real input
  (`xdotool` on X11). Check an IME preedit with ibus. Dump the AT-SPI tree of
  the native controls. Fix what fails. Record the results in
  `docs/platforms.md`.
- **Win32 (FW-011).** Per-monitor DPI v2 (move between monitors with
  different scale), the missing widget kinds (for example `switch`,
  `search_field`, `spinner`), a real installed IME (Microsoft Japanese IME and
  Pinyin) and a parity table for AppKit, GTK, Win32 and web. The real-IME and
  multi-monitor checks wait for a Windows machine (Q2).

## 8. Grid content (FW-010)

- New content type `layout.Grid`: `cols x rows` cells in a monospace font.
  Each cell has a grapheme (or empty), a foreground, a background and flags:
  bold, italic, underline, strikethrough, inverse, faint, wide (two columns).
  A cursor has a position and a shape (block, bar, underline).
- The app gives a `Grid` view on its own cell memory (no copy each frame).
  A row fingerprint lets damage redraw only the changed rows.
- Renderers draw background runs as rects and text runs of one style as one
  text call. All built-in renderers (Quartz, Cairo, Direct2D, Canvas2D) and the
  test renderer support it. External renderers (z2d, ThorVG) are follow-ups
  in their own repositories.
- Cell metrics come from the text context: `cellSize(font, size)`.
- Input: a focused drawn element already gets keys and `textInput`. A raw key
  mode (no keymap commands) lets a terminal get every key.
- An example (`examples/grid.zig`) shows a scrolling text grid.

## 9. Touch text entry and accessibility (FW-013, FW-014, FW-016)

### 9.1 Touch (FW-013)

- On the web, DOM text controls give inline entry and the on-screen keyboard.
- Drawn text editors on the web use a hidden `<textarea>` mirror at the caret
  (or `EditContext` where the browser has it). This gives inline entry, IME
  and the on-screen keyboard. `ctx.systemText` stays for hosts with no inline
  path.
- Safe area: `ui.safeArea()` gives the insets (from
  `env(safe-area-inset-*)` on the web, zero on the desktop).
- On-screen keyboard: the web platform follows `visualViewport` and changes
  the viewport size. The runtime scrolls the focused element into view.

### 9.2 Accessibility (FW-014, FW-016)

- Drawn elements get semantics in their declaration: `role` (button, link,
  text, heading, list, list item, image, group, text input, checkbox, ...),
  `label`, `value`, state (checked, selected, expanded, disabled) and actions
  (press, focus, scroll into view).
- Drawn widgets set their semantics themselves. Text and rich text are
  `text` by default.
- Each frame, the runtime builds an accessibility tree of drawn elements and
  native controls, and gives the platform the changes (added, removed,
  changed nodes).
- Bridges: web (an ARIA DOM mirror for drawn content), AppKit
  (`NSAccessibilityElement` children of the host view), GTK
  (`GtkAccessible`), Win32 (UI Automation fragments).
- The virtual list tells assistive technology the total row count
  (`aria-rowcount` and the platform equivalent).
- Tests: `Harness` queries the tree by role and label.

## 10. Browsers and devices

| Browser | How it is tested |
|---|---|
| Chrome, desktop | Playwright Chromium, CI. |
| Firefox, desktop | Playwright Firefox, CI. |
| Safari, desktop | Playwright WebKit in CI; Safari on this Mac by hand before a release. |
| Chrome, Android | By hand before a release (install, IME, keyboard resize). |
| Safari, iOS | By hand before a release (install to home screen, keyboard, safe area). |

## 11. What an all-Zig client needs (input for the app port)

An app that moves its client logic to Zig needs these parts. Most are not
UI. The list says where each part should come from.

| Need | Native | Web | Proposal |
|---|---|---|---|
| HTTP client with TLS | `std.http.Client` (TLS 1.3 in std) | `fetch` through JS | A small portable package with one API and two back ends (FW-015 gives the web hooks). Design: [networking](networking.md). |
| WebSocket client | No std client. A third-party package or a small own client on `std.http`. | Browser `WebSocket` through JS | Same package as HTTP. |
| JSON | `std.json` | `std.json` (in wasm) | No work. A code generator from a JSON schema to Zig types is app work. |
| Async work, cancel | `app.Task` on threads | No threads. JS promises. | Done with FW-015: async imports (`Update.runImport`). A native thread runs the operation's Zig function, and the page runs a promise on the web. |
| Many results from one start (WebSocket, event stream) | A task thread that posts items | JS callbacks | Done with FW-022: streams (`Update.runStream`, `Update.streamSend`), with a budget for back pressure. |
| Timers | `ui.every`, `ui.after` | Same, through the web loop | Done with FW-003. |
| Persistent storage | Files, or SQLite (C, links with Zig) | `localStorage`, IndexedDB, OPFS | A key-value interface with per-platform back ends. SQLite on wasm is possible but large (about 1 MB). |
| Secrets (tokens) | Keychain, libsecret, Windows Credential Manager | No secure store; cookies or storage | Separate package. |
| Sign-in (OAuth with PKCE) | `std.crypto`, open the system browser | Redirect in the same tab | App work; fabrum needs "open URL" (native) and the page URL (web). |
| URL routing | No | `history.pushState` under the path prefix | FW-006: the page URL and history as a web service. |
| Open a URL, notifications | Platform services | `window.open`, `Notification` | Add to `Services` (follow-up). |
| App JS calls on the web | No | Custom imports | Done with FW-015: `start(url, { imports })`, `fabrum.post` and `interop.onPost`. |

## 12. Questions and answers

Answers from the user on 2026-12-01:

- **Q1.** Web rich text uses DOM text: browser selection, touch handles,
  find in page and accessibility. Canvas text stays for drawn widgets.
- **Q2.** A Windows machine is available, but not now. FW-011 does the
  code, CI and synthetic checks first. The real IME and multi-monitor DPI
  checks wait for the machine.
- **Q3.** The orchestrator may push `trunk` to `origin` to run CI, and may
  publish the web example on GitHub Pages.
- **Q4.** The Linux container on this Mac is enough for now. A run on a real
  Linux desktop can come later.

Open:

- **Q5 (app port).** Should the portable HTTP and WebSocket package live in
  the fabrum organization (for example `fabrum-net`) or in the app?
