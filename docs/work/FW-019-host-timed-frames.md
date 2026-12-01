# FW-019: Timed frames on AppKit and GTK

- **Status:** Merged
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
- 2026-12-01: A Codex plan agreed with this design: one one-shot timer for each window on both hosts, set from `nextFrame()` after each frame and input event. A display link was not used: `ui.animate` asks for a frame each frame, so the run loop already drives it, and the build does not set a macOS version.
- 2026-12-01: AppKit. `fabrum_appkit_schedule_frame` and `fabrum_appkit_cancel_frame` in `shell.m` keep one `NSTimer` for each window in `NSRunLoopCommonModes`. A timer due within 2 ms of the new one stays, so mouse moves do not make new timers. `invalidate` and `release` cancel the timer. The timer block holds the window context weakly.
- 2026-12-01: GTK. `fabrum_gtk_schedule_frame` and `fabrum_gtk_cancel_frame` keep one `g_timeout_add_full` source for each window. The source holds a reference to the window state, and its destroy notify releases it. `fabrum_gtk_close_now` cancels it.
- 2026-12-01: Test `test/native_timed_frames.zig`, in `zig build test-windows`. A watcher thread checks that `ui.every` fires 5 times and `ui.after` fires once with no input, that the timer stops when the view stops declaring it, and that an idle window runs 0 frames in 1.5 s. With the AppKit change disabled the test fails (timers do not fire). It passes on AppKit (8 frames in all), on GTK under Xvfb (7) and on GTK under Weston (7).
- 2026-12-01: `examples/long_list.zig` streams with `ui.every` again. Its test uses `h.advance`.
- 2026-12-01: The cut word. The classic scroller (a mouse is attached) takes 15 points from the `NSScrollView` clip view. The list rows wrapped against the full view width (480), so the right 15 points of a line were cut at 465. Fix: `Backend.VTable.scrollerWidth` (new, optional). AppKit gives the classic scroller width, or 0 for overlay scrollers. `Ui.nativeOpen` adds it to the right padding of a vertical scroll view. `fitDocument` makes the document as wide as the view on an axis that does not scroll, so the extra width does not scroll sideways. The snapshot shows no cut word. The regression test is in `src/app/hybrid_test.zig` (the fake tree has `scroller_width`).
- 2026-12-01: Results. `zig build test` and `zig build test -Dplatform=native` pass on this Mac. `zig build test-windows -Dplatform=native` passes. `tools/linux/run.sh --xvfb` and `--weston` with `zig build test-windows -Dplatform=gtk` pass. `zig build test -Dplatform=gtk` in the container has 1 failure: `render.cairo.test.rich text draws runs, backgrounds and decorations` (`link_pixels > 20`). This code is not part of the change. I did not run it on `trunk`.
- 2026-12-01: `zig build test` sometimes prints `failed command` lines for test binaries that logged watchdog warnings while other builds loaded the machine. The exit code was 0 each time.
- 2026-12-01: Review by a Codex agent, 2 findings. (1) Fixed: the scroller style can change while the window is idle. The shell now observes `NSPreferredScrollerStyleDidChangeNotification` and requests a frame for each window. (2) Rejected: the gutter stays reserved when a classic scroller is hidden because the content is short. A gutter that follows the scroller makes the text wrap again when the scroller shows, which can flip the layout in a loop. The cost is 15 points of right margin. It is in `docs/platforms.md`.
- 2026-12-01: Merged into `trunk`. Orchestrator answers: timers of hidden windows stay a follow-up (an app can stop declaring its timers when it hides a window). The Cairo rich text test failure in the Linux container is checked against the CI Linux job of `trunk`.

## Follow-ups

- A hidden window keeps its timers. A hidden window with a fast timer uses CPU time. A later item can suspend the timer while the window is hidden and request a frame when it shows.
- The Cairo rich text test failure in the Linux container needs a look.
