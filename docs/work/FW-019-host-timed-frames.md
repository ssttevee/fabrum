# FW-019: Timed frames on AppKit and GTK

- **Status:** Planned
- **Depends on:** none
- **Branch:** `fw/019-host-timed-frames`

## Goal

Make the AppKit and GTK hosts run a frame when the runtime asks for one in the future, so that `ui.every`, `ui.after`, `ui.frameAt` and `ui.animate` work in a window.

## Scope

- Read `Runtime.nextFrame()` after each frame, as the Win32 host does, and arm one timer for the due time (AppKit: an `NSTimer` or a display link for `animate`; GTK: `g_timeout_add` or a frame clock tick callback). Cancel or move the timer when the due time changes.
- No timer and no frames when the app is idle.
- A test or an example that checks a timer fires in a window on both platforms (AppKit on this Mac; GTK in the Linux container).
- Look at the snapshot of `examples/long_list.zig` on AppKit: a wrapped word is cut at the right edge ("streamed" shows as "streamec"). Find the cause (the native scroll view width against the row width, or text measure) and fix it.
- Document the frame scheduling of each host in `docs/platforms.md`.

## Acceptance criteria

- `ui.every` fires in an AppKit window and in a GTK window (X11 and Wayland in the container).
- An idle window runs no frames.
- The long list snapshot shows no cut words.
- `zig build test` passes.

## Log

- 2026-12-01: Planned, from the FW-007 report: only Win32 reads `Runtime.nextFrame`. The orchestrator confirmed that `appkit.zig` and `gtk.zig` do not call it.

## Follow-ups

- None yet.
