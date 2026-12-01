# FW-003: Web platform core

- **Status:** Merged
- **Depends on:** none
- **Branch:** `fw/003-web-core`

## Goal

Run a fabrum app in the browser: `.web` platform, wasm32 build, JS host, frame loop, Canvas2D renderer for drawn content, and input.

## Scope

- Make `.web` an implemented platform kind for `wasm32-freestanding` (`native` on wasm, and `-Dplatform=web`).
- Add the JS host module `src/app/platform/web/fabrum.js` (ES module, no npm). It loads the wasm, runs the loop on `requestAnimationFrame` only when a frame is due, and forwards pointer, wheel, touch, key, focus and resize events.
- Give the runtime a clock, a log (console) and a random source through imports. Do not use `std.Io.Threaded` on the web.
- Add `fabrum.render.Canvas2D`: each canvas layer is a `<canvas>` scaled by `devicePixelRatio`. Zig encodes the commands of a layer into one buffer; JS draws it. Text measure through `measureText`, with the existing cache.
- Until FW-005, the web `Backend` creates no native controls, so widgets fall back to drawn ones.
- Build output: `zig build web` installs `zig-out/web/counter/` with `index.html`, `fabrum.js` and `counter.wasm`, with relative URLs only.
- A test step that runs the wasm in Node (no browser) for the frame loop and the command buffer. Browser tests come with FW-006.
- Document the platform in `docs/platforms.md` and the renderer in `docs/renderers.md`.

## Acceptance criteria

- The counter example runs in Chrome and Safari on this Mac from a static server under a path prefix (for example `/sub/dir/`). Buttons are drawn and work with the mouse and the keyboard.
- Text is sharp at `devicePixelRatio` 2.
- No frames run while the app is idle (checked with a frame counter).
- `zig build test` passes; the Node test passes.

## Log

- 2026-12-01: Planned.
- 2026-12-01: Design plan from a Codex child (gpt-6.1-terra, high). It agreed with the
  export-based ABI. Decisions that differ from the plan:
  - The counter web root is `examples/counter_web.zig`, a second root file that imports
    `counter.zig`. `counter.zig` is unchanged. A root file with `pub fn main` makes
    `std.start` compile `std.Io.Threaded`, which does not build for freestanding.
  - One image-free command format (version 1) with five opcodes. Images and pictures are not
    drawn yet (see Follow-ups).
  - `fabrum_key` passes the DOM `key` and `code` through a 256-byte scratch area, not through
    `fabrum_alloc`, so a key event allocates nothing.
- 2026-12-01: Implemented.
  - `platform.zig`: `web` option, `implemented(.web)`, wasm check. `Surface.canvas2d: u32`.
  - `web.zig`: `App(Root)`, `exportApp`, `io` (a copy of `std.Io.failing` with a clock and
    random bytes), `std_options.logFn`, `panic`. `keys.zig`: DOM key mapping (host tests).
  - `render/canvas2d.zig`, `canvas2d/encode.zig` (host tests), `canvas2d/font.zig` (host tests).
  - `fabrum.js`: `Fabrum` class (no DOM, takes an `env`), and `start` (DOM binding).
  - `build.zig`: `web`, `test-web-node`; `zig build test` compiles the web example and checks
    that `-Dplatform=web` on a non-wasm target is a compile error.
  - Every place in `src/app/` that needs Io or threads: the message queue mutex (works when not
    contended, single thread), `Io.Clock.awake` in the runtime and profiling (the clock
    import), `Task` (`Io.Group.concurrent` returns `error.ConcurrencyUnavailable`; FW-015),
    `Runtime.poster()` (works from the one thread), `std.log` (the `logFn`), `std.Thread`
    (only in tests). Nothing else.
- 2026-12-01: Numbers. Counter module at `ReleaseSmall`: 210,782 bytes (72,410 gzip).
  `fabrum.js`: 25 KB with comments. The Node test runs 10 checks in about 1 second.
- 2026-12-01: Manual check, served from `/sub/dir/counter/` by `python3 -m http.server` on
  port 8765, driven by Playwright (installed in `.tools/pw`, not committed):
  - Chromium 159 (headless shell), WebKit (Playwright build 2388, the Safari engine), and the
    installed Google Chrome (a separate instance; port 9333 was not touched).
  - At `devicePixelRatio` 2 the canvas is 1200x800 for a 600x400 page; text is sharp.
  - Mouse clicks count (3 clicks, count 3). Touch taps count (Chromium and WebKit with touch).
    Tab moves the focus ring; Space activates the focused button.
  - No animation frames in 1.5 s of idle time, in Chromium and WebKit (a counter in
    `requestAnimationFrame`).
  - Dark color scheme gives the dark theme and background.
  - Safari.app itself was not driven (no automation permission). The WebKit build is the
    stand-in. Open question for the reviewer: do a manual pass in Safari.app.
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). Fixed:
  - A zero-size host made `nextFrame` report a frame for ever. It now reports idle until a resize.
  - A wheel event told the page to block its scroll for any painted element. It now uses
    `mouseResult().scrolled`.
  - Shift-Tab into the host focused the first element. The Shift state is now read in the
    capture phase of the document.
  - Borders with unequal widths drew corner overlaps twice with a translucent color. The four
    rectangles no longer overlap.
  Not fixed, with reason:
  - Unequal borders ignore corner radii. Quartz does the same; a path with outer and inner
    shapes is a follow-up.
  - Letter spacing without the canvas property draws per character. It is a rare fallback; the
    docs say so.
- 2026-12-01: Merged into `trunk`. The merge with FW-004 needed a fix: `rich_text` in the Canvas2D encoder (fragments as `text` operations, fills as `rect` operations), `@alignCast` in the rich text content glue for wasm32, and `italic` in the CSS font string.
- 2026-12-01: Orchestrator decisions on the open questions: CI runs `test-web-node` (FW-006 adds the web job). The keyboard exit policy for drawn focus goes to FW-014. A manual pass in Safari.app goes on the release checklist (FW-017).

## Follow-ups

- DOM controls: FW-005. Services and PWA: FW-006.
- Images and pictures in Canvas2D (`createImageBitmap`, with a cache keyed by the bitmap).
  The encoder counts them in `Stats.skipped`.
- Input method composition: `isComposing` key events are ignored. Needs a hidden text input
  (FW-005 or FW-013).
- Keyboard exit from the host: drawn focus wraps, so Tab does not leave the host until focus is
  cleared. Needs a policy (FW-014).
- `Scene` layers with a native backend: `App.frame` draws layer 0 only. FW-005 adds layers.
- Theme changes at run time (`prefers-color-scheme`, `prefers-reduced-motion`) are read once.
- Fonts: `measureText` runs before web fonts load. A layout pass after `document.fonts.ready`
  is not done.
