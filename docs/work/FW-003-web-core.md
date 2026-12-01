# FW-003: Web platform core

- **Status:** Planned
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

## Follow-ups

- DOM controls: FW-005. Services and PWA: FW-006.
