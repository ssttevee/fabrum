# Platforms

A platform is what hosts a fabrum app. A toolkit platform owns the window and
its chrome, the event loop, the menus, the dialogs, the clipboard and the
standard controls; fabrum owns one host view per window and lays out
everything in it, native controls and drawn content alike. The `none`
platform has no built-in host: the app's own code drives the runtime, and
every widget is drawn.

For an event-loop walkthrough, see [hosting](guides/hosting.md); for a reusable
integration, see [writing a platform](guides/writing-a-platform.md).

## The build option

The platform is chosen when fabrum is built, with its `platform` option
(`-Dplatform=...` on the command line, `.platform = ...` in
`b.dependency`), independently of the target OS:

| Option | On | `app.platform.kind` | Status |
|---|---|---|---|
| `native` | macOS | `.appkit` | implemented |
| `native` | Linux | `.gtk` | implemented |
| `native` | Windows | `.win32` | implemented; real-machine checks are in the [release checklist](release-checklist.md) |
| `native` | wasm32-freestanding | `.web` | implemented: DOM controls, see [the web platform](#the-web-platform) |
| `web` | wasm32-freestanding | `.web` | same as `native` on wasm |
| `gtk` | anywhere GTK 4 is | `.gtk` | implemented |
| `qt` | | `.qt` | compile error |
| `sdl` | | `.sdl` | compile error |
| `none` | anywhere | `.none` | implemented |

The resolver maps other non-wasm targets to `.gtk`, but the build only
automatically links GTK for `native` on Linux; use `-Dplatform=gtk` on
other targets with GTK.

`app.platform.kind` is known at compile time. Namespaces of platforms not in
the build (`app.platform.appkit` in a GTK build) are compile errors when
used, so code naming them sits behind a `kind` check; `app.platform.current`
is the namespace of `kind`. Using `fabrum.app` on a platform that isn't
implemented fails compilation with a message naming it and suggesting
`none`; `fabrum.layout` alone builds with any option.

## Overlay windows

For a worked badge with a separate controller, see the
[overlay window guide](guides/overlay-windows.md).

The policy-aware window API is implemented on AppKit, GTK and Win32.

`app.platform.current.Window(Root, policy)` creates a window type with an
`app.WindowPolicy` known at compile time. `WindowWith(Root, Renderer, policy)`
selects its renderer. Existing `App(Root)` and `AppWith(Root, Renderer)` keep
the default window policy. Open a descriptor with
`application.open(WindowType, props, window_options, init_options)` and borrow
it with `application.get(WindowType, id)`.

Policy fields select decorations (`system` or `none`), background (`system`
or `transparent`), level (`normal` or `floating`), activation (`normal` or
`never`), pointer input (`normal` or `passthrough`), shadow (`system` or `none`),
and placement (`automatic` or `positioned`). Defaults preserve ordinary
application windows. Size, title, initial `visible` state, and `position`
belong to runtime window options. Positioned AppKit coordinates are screen
points measured from the primary screen's top-left corner. Win32 positions are
the outer window's top-left in virtual-desktop physical pixels, including
negative coordinates on monitors left of or above the primary monitor. On
Win32, `position` must be supplied exactly when `placement = .positioned`;
inconsistent options, nonfinite coordinates or coordinates outside signed
32-bit bounds return `error.InvalidWindowPosition` before native allocation.

AppKit supports the full overlay policy: borderless transparent windows,
floating level, nonactivation, whole-window pointer passthrough, no shadow,
and explicit positioning. Nonactivating windows do not become key when shown. Dialog and popup services return `error.Unsupported` on these windows; declarative native alerts return `error.NonactivatingNativeAlertUnsupported` before creating a sheet.
`passthrough` applies to the entire native window, including painted pixels;
it does not perform per-element hit testing. Keep controls in another window.

Win32 supports all seven policy settings. Transparent windows require
`decorations = .none` at compile time. The host composes premultiplied drawn
canvas layers into a per-pixel-alpha layered root window. Native HWND controls
are unsupported in transparent windows and return
`error.TransparentNativeControlsUnsupported`. All native declarations, including
menu items and alerts, are rejected in transparent windows. Use drawn controls
inside the overlay. Whole-window
passthrough includes painted pixels and applies across processes; never-activate
windows neither activate when shown nor take focus on pointer input. Native
creation remains hidden; the wrapper presents only when `visible` is true.
`automation().windowFrame()` reports outer bounds in physical desktop pixels.
Services that open dialogs or popup menus return `error.Unsupported` for
never-activate windows, preserving their nonactivation contract.
Declarative native alerts on those windows return
`error.NonactivatingNativeAlertUnsupported` before creating a dialog.

The current GTK 4 host supports borderless transparency and whole-window
pointer passthrough. Passthrough requires `decorations = .none` so a window
manager frame cannot intercept input. Transparency and input shaping depend
on the display/compositor and can fail during window creation with
`error.TransparentWindowUnsupported` or `error.PointerPassthroughUnsupported`
(`error.DisplayUnavailable` means no display could be opened). The built-in
GTK host rejects floating level, nonactivation, explicit global positioning,
and shadow suppression at compile time. A non-null runtime `position` on GTK
returns `error.PositionUnsupported`. These are limitations of this host,
not a claim that every Wayland or X11 implementation lacks these features.
No unsupported policy silently falls back. `app.window_policy.capability`
reports `supported`, `unsupported`, or `runtime` for each host/feature.

`application.hide(id)` hides a window while keeping its runtime and ID alive.
`show(id)` (also `present(id)`) shows it according to its activation policy.
These native application methods return false for stale IDs. Closing still
runs close guards and destroys the window. Direct window instances expose
`hide()` and `present()` too.

Run [`examples/overlay.zig`](../examples/overlay.zig) with
`zig build run-overlay` on macOS or Windows for the full native overlay, or
`zig build run-overlay -Dplatform=gtk` for its explicitly named GTK transparent
badge variant. A separate controller window shows, hides, and quits the
click-through badge. GTK keeps its normal activation, stacking, shadow, and
placement behavior.

`zig build test-overlays` exercises native visibility, policy identity, focus,
state preservation, and teardown. It writes `/tmp/fabrum-overlay-appkit.png`
or `/tmp/fabrum-overlay-gtk.png` for alpha inspection. GTK 4.24.1 on macOS
currently emits `gdk_surface_thaw_updates` criticals when hiding and showing
a window; `G_DEBUG=fatal-criticals` therefore aborts this test. The independent
[`test/gtk_hide_repro.c`](../test/gtk_hide_repro.c) reproduces it without Fabrum.
The regular test still checks the lifecycle assertions; this does not establish
GTK behavior on other display backends.

On Windows, `zig build test-overlays` checks live root upload pixels and PNG
alpha, actual cross-process pointer passthrough, focus preservation, visibility,
positioning, empty-scene clearing, and bounded composition recovery. It is also
included in the sequential `test-windows` suite. Use
`zig build build-win32-overlays check-win32-policies` for compile-only checks.
The desktop regression uses the current monitor; physical mixed-DPI transitions
and real driver resets still require manual validation.

## Multiple windows

Start with the [multiple-window guide](guides/multiple-windows.md) for ownership,
shared documents and closing behavior.

AppKit, GTK and Win32 expose `Application` (or `ApplicationWith(Renderer)`) for
programs with multiple windows. Initialize it at a stable address with
`init(gpa, io, .{})`, then call
`openWindow(Root, props, window_options, init_options)` for each window.
The returned `app.WindowId` identifies that window until it closes. Each
window owns its component runtime, native controls, renderer, focus,
scrolling, tasks and damage. Windows may use different root component types.

[`examples/windows.zig`](../examples/windows.zig) is a complete example:
`zig build run-windows` opens two views of one document, and a button opens
more. The document and controller outlive their windows. Components borrow
a controller service through `provide`; it requests a frame in each live
window when shared document data changes. Component-local click counts
remain independent.

| Application operation | Effect |
|---|---|
| `openWindow(Root, props, window_options, init_options)` | Allocate and mount a window, returning its `WindowId`. |
| `open(WindowType, props, window_options, init_options)` | Open a descriptor with a compile-time policy; its renderer must match the application. |
| `show(id)` / `present(id)` | Show a live window according to its activation policy. Returns false for a stale ID. |
| `hide(id)` | Hide without destroying state or cancelling tasks. Returns false for a stale ID. |
| `get(WindowType, id)` | Borrow the exact descriptor type, including its policy; null for stale or mismatched IDs. |
| `requestFrame(id)` | Schedule that window to rebuild its view. Returns false for a stale ID. |
| `close(id)` | Request a guarded close, deferred until the current callback returns. Returns false for a stale ID. |
| `quit()` | Request application quit, asking each window's guard. |
| `window(Root, id)` | Borrow a typed window pointer for host integration or automation; null for a stale ID or the wrong root type. |
| `run()` | Run the application's single native event loop. |

Keep application operations on the native event thread. A borrowed window
pointer, native handle or automation value must not outlive its window.
Store `WindowId` for later operations: IDs carry generations, so closing
and reopening a window cannot retarget an old ID to the new window.
`Handler` values remain local to their runtime; do not send one through a
different window's `Poster`. For shared documents, notify the owning
application service and invalidate the affected window IDs.

Closing a window cancels its runtime tasks and disconnects native replies
before releasing its runtime. Task cancellation is cooperative. Work that
must outlive an editor window belongs to an application-owned service;
stop any external producers using that window's raw `Poster` before the
runtime is destroyed.

`Application.InitOptions` accepts `.quit_on_last_window_closed = false` to keep the application
running without windows; the default is true. An explicit application quit
still exits. Quit guards run one at a time. A window can approve with
`ctx.quit()` or cancel with `ctx.cancelClose()`; no window closes for that
quit until all have approved. `ctx.close()` approves only its own window's
close. Shared document state is not rolled back when a quit is cancelled.

`App(Root)` and `AppWith(Root, Renderer)` remain convenient single-window
entry points. The renderer contract is unchanged: every draw receives that
window's surface, commands and damage.

Custom hosts can use the toolkit-independent `app.Application` coordinator
with their own erased `app.Window` callbacks. Queue close/quit requests,
then call `drain()` at a safe point after runtime/native callbacks return.
The host is responsible for stable window storage, frame scheduling and
stopping callbacks before destroying a window.

## Platform parity

This table shows what each platform provides. Each native name is the
control the platform creates for the common widget kind. On the web, the
native controls are DOM elements.

| Widget kind | AppKit | GTK 4 | Win32 | Web |
|---|---|---|---|---|
| `button` | `NSButton` | `GtkButton` | `BUTTON` push button | `<button>` |
| `checkbox` | `NSButton` checkbox | `GtkCheckButton` | `BUTTON` auto checkbox | `<input type=checkbox>` |
| `switch` | `NSSwitch` | `GtkSwitch` | `BUTTON` push-like toggle, shows its title or On/Off | `<input type=checkbox role=switch>` |
| `slider` | `NSSlider` | `GtkScale` | trackbar | `<input type=range>` |
| `text_field` | `NSTextField` | `GtkEntry` | `EDIT` | `<input type=text>` |
| `text_area` | `NSTextView` in a scroll view | `GtkTextView` | multiline `EDIT` with a scroll bar | `<textarea>` |
| `search_field` | `NSSearchField` | `GtkSearchEntry` | `EDIT` with a cue banner and a clear button | `<input type=search>` |
| `secure_field` | `NSSecureTextField` | `GtkPasswordEntry` | `EDIT` with `ES_PASSWORD` | `<input type=password>` |
| `progress` | `NSProgressIndicator` bar | `GtkProgressBar` | progress bar (marquee when unknown) | `<progress>` |
| `spinner` | `NSProgressIndicator` spinning | `GtkSpinner` | ring of twelve dots, drawn by a timer | `<div role=progressbar aria-busy=true>` |
| `dropdown` | `NSPopUpButton` | `GtkDropDown` | `COMBOBOX` drop-down list | `<select>` |
| `radio_group` | radio `NSButton`s | `GtkCheckButton` group | radio `BUTTON`s in one compound control | radio `<input>`s in a `<fieldset>` |
| `stepper` | `NSStepper` and field | `GtkSpinButton` | `EDIT` and up-down control | `<input type=number>` |
| `label` | `NSTextField` label | `GtkLabel` | read-only `EDIT` | `<div>` (selectable when the spec says so) |
| `scroll_view` | `NSScrollView` | `GtkScrolledWindow` | `FabrumScroll` window with scroll bars | scrolling `<div>` |
| `menu_item` | `NSMenu` | menu bar | `HMENU` | none (a page has no menu bar) |
| `alert` | `NSAlert` sheet | `GtkAlertDialog` | modal dialog | `<dialog>` |

| Service or feature | AppKit | GTK 4 | Win32 | Web |
|---|---|---|---|---|
| `message`, `confirm` | yes | yes | yes | yes, `<dialog>` |
| popup `menu` | yes | yes | yes | yes, a DOM popover |
| `openFile`, `openDirectory` | yes | yes | yes | `openFile` gives names and bytes; no `openDirectory` |
| clipboard | yes | yes | yes | yes, `navigator.clipboard` |
| `editText` | no | no | yes | yes, a `<dialog>` with a field |
| IME in a drawn editor | `NSTextInputClient` marked text | preedit | IMM `WM_IME_*` | a hidden `<textarea>` at the caret |
| Candidate window at the caret | `firstRectForCharacterRange:` | system | IMM and `IMR_QUERYCHARPOSITION` | the browser, at the hidden `<textarea>` |
| Per-monitor scale change | system | system | `WM_DPICHANGED` | `devicePixelRatio` |
| High contrast | system | system | system colors | CSS system colors |
| `Options.dark` | per window | process wide | per window | `prefers-color-scheme` |
| `automation().snapshot` | yes | yes | yes | no (Playwright screenshots) |

Win32 has no gap in the common widget set. Two native looks differ from the
other platforms. A Win32 switch looks like a toggle button, not a sliding
switch, because Windows has no standard switch control. A Win32 spinner is
drawn by fabrum in a native `STATIC` window, because the standard progress
control only animates a bar. Real checks on a Windows machine remain open. The
"Win32 manual checklist" below lists them.

## Frame scheduling

Every host runs a frame when `Runtime.nextFrame()` says one is due. The
timers `ui.every` and `ui.after`, and `ui.frameAt` and `ui.animate`, depend
on this. An idle window has no timer and runs no frame.

| Host | Frame due now | Frame due later | Idle |
| --- | --- | --- | --- |
| AppKit | `fabrum_appkit_request_frame` runs the frame on the next main queue turn | one `NSTimer` for each window, in the common run loop modes | no timer |
| GTK | an idle source, `fabrum_gtk_request_frame` | one `g_timeout_add_full` source for each window, at the default priority | no source |
| Win32 | a window timer | one window timer for each window | no timer |
| Web | `requestAnimationFrame` | one `setTimeout` | nothing scheduled |

On AppKit and GTK, the host does these steps after each frame, input event,
native event and drained message:

1. If the runtime needs a frame now, cancel the timer and request a frame.
2. If `nextFrame()` gives a future time, arm the one timer of the window
   for that time. A timer that is due at the same time (within 2 ms) stays.
3. If `nextFrame()` gives null, cancel the timer.

The delay is the due time minus the host clock, in whole milliseconds,
rounded up, with a minimum of 1 ms. The timer clears itself when it fires,
and then it requests a coalesced frame. That frame sets the next timer.

Each window has its own runtime and its own timer. A window of an
`Application` does not share a timer with another window. The shell cancels
the timer when the window closes.

- **AppKit.** The `NSTimer` runs in `NSRunLoopCommonModes`. Timed frames
  also run during a live resize and while a menu is open. The host does
  not use a display link: an animation (`ui.animate`) asks for a frame
  each frame, so the frames follow the run loop. A timer needs no macOS
  version later than the one that fabrum already needs.
- **GTK.** The timeout source holds a reference to the window state. The
  destroy notify of the source releases it. The same code serves X11 and
  Wayland. A frame clock tick callback works only while the window is
  mapped, so the host does not use it.
- **Hidden windows.** A timer of a hidden window still fires. A window
  that declares a fast timer uses CPU time while it is hidden.

`zig build test-windows` runs `test/native_timed_frames.zig` on each
toolkit host. The test checks that `ui.every` and `ui.after` fire with no
input, that the timer stops when the view stops declaring it, and that an
idle window runs no frame in 1.5 s.

## Win32 (Windows)

`-Dplatform=native` on Windows selects `app.platform.win32`, using Windows
controls and Direct2D/DirectWrite for drawn content. This implementation targets
Windows 10 version 1703 and later, including Windows 11. Build with Zig's Windows
toolchain and the Windows SDK. `zig build examples` builds the counter and
multi-window examples; `zig build run-counter` opens the counter.

This implementation provides the full common widget set: buttons,
checkboxes, switches, text fields and areas, search and secure fields, sliders,
progress indicators, spinners, dropdowns, radio groups, steppers, labels and
scrolling containers. It also provides a per-window menu bar, declarative
alerts, clipboard access, message/confirmation dialogs, file and directory
choosers, native popup menus and owned native text-entry requests. See
"Platform parity" above.

A switch is a checkbox with the push-button look (`BS_PUSHLIKE`). It keeps the
keyboard, focus and accessibility behavior of a checkbox. It shows its title,
or "On" and "Off" when the title is empty. A search field is an `EDIT` with a
cue banner for its placeholder. A child button at its right end clears the
text. The button shows only when the field has text, and one change event
follows a clear. A spinner is a `STATIC` window that a timer redraws every
80 ms. It draws twelve dots in the window text color. Its size is 16 or 32
points. Run `zig build test-win32-widgets` for these controls. The test is
also included in `zig build test-windows`.

Radio groups support rows or columns and an empty selection. Steppers use
floating-point ranges and increments, committing typed input on Enter or focus
loss. Menu shortcuts use Control with a single BMP character. Declarative
alerts disable their owning window until dismissed and deliver each button
response once. Run
`zig build test-win32-controls` for the native controls regression, also
included in `zig build test-windows`.

File and directory choosers use Windows' modern file dialog. File requests
support extension filters and return UTF-8 filesystem paths; directory requests
ignore extensions. Popup menus support nested submenus, disabled items, headers
and separators, and preserve the full `usize` item ID, including zero.
Requests copy their input and run through a shared queue. Closing an owner
cancels its queued and active requests. Run `zig build test-win32-services`
for the service regression, also included in `zig build test-windows`.
It separates injected replies from native popup selection, Unicode file and
directory selection, cancellation, owner closure and cross-window queuing.
Popup placement is checked at the current desktop DPI; cross-monitor DPI
transitions still need manual validation.

Native text measurements use the control font, with native ideal sizes for
buttons and radio items. Control fonts follow the window DPI. Labels support
point sizes, secondary text color, wrapping and read-only selection/copy.
Changing wrapping replaces the underlying edit HWND while retaining the widget
handle, text selection and focus. Other label style updates retain the HWND.
Run `zig build test-win32-metrics` for sizing, label and font-lifetime regressions.
This checks native line layout and GDI resource cleanup at the current monitor's
DPI; it does not compare raster pixels or exercise physical monitor transitions.
Custom dialogs own DPI-aware system message fonts; children borrow them until
replacement or destruction. Text service dialogs follow their owner palette,
high-contrast colors and font refresh, and relayout on DPI changes. Text entry
and response heights follow the installed font; response widths include measured
labels and padding. Text dialogs grow within the monitor work area and stack
responses on narrow work areas. Alert
buttons use native font measurements. Alert dialogs fit
the current monitor work area, with a keyboard-scrollable read-only body for
long messages. Some native control padding and minimum sizes remain fixed.
If response rows exhaust the work area, the dialog scrolls vertically and brings
each response into view on keyboard focus; all declared buttons remain available.

### Per-monitor DPI

The manifest in `windows.manifest` declares PerMonitorV2. A consumer must embed
it. On `WM_DPICHANGED` the window takes the suggested rectangle first. Then it
replaces the font of every native control and moves every native control to its
new pixel frame. Native frames are in points, and the runtime sets them again
only when they change. The window must therefore move the controls itself.
Then it recomputes the scroll ranges, fits the canvas layers and requests a
frame. The next frame measures the controls again with the new fonts and places
the caret and candidate window. Message dialogs, text dialogs and popup menus
use the DPI of their own window.

`automation().injectDpi(dpi)` is a test seam. It overrides the DPI that the
platform reads. It sends the same `WM_DPICHANGED` that Windows sends, with the
suggested rectangle scaled to match. Zero removes the override. The seam does
not change the real DPI of the window, and it is process wide. It checks the
relayout, font and canvas scale logic. It cannot check what Windows does when a
window crosses a real monitor edge.

### Input methods

Native edit controls handle IME composition. The drawn editor uses IMM32 and
the default input context of its canvas window. `WM_IME_SETCONTEXT` hides the
system composition window, because the editor draws the preedit text itself.
The candidate window stays visible. The editor moves it with
`ImmSetCandidateWindow` after each frame, so it follows scroll and DPI changes.
It also answers `IMR_QUERYCHARPOSITION` with the caret position, line height and
canvas rectangle on the screen, for input methods that ask for it. Reconversion
(`IMR_RECONVERTSTRING`) and document feed (`IMR_DOCUMENTFEED`) get the default
answer, which means "not supported". The editor has no Text Services Framework
text store. Windows routes composition through its IMM32 compatibility layer.

Native edit controls handle IME composition. Drawn fields display
underlined preedit separately from their model, replace the selection on commit,
and preserve it on cancellation. Win32 converts IMM UTF-16 cursor positions to
UTF-8 byte offsets, and places composition/candidate windows at the drawn caret.
Placement maps logical document points through the canvas's visible origin into
the input HWND, including native scrolling, rebasing and cropped viewports. Text remains
left-to-right; bidirectional shaping and IME reconversion are not implemented.

`Services.editText` uses an owned native EDIT request with OK/Cancel. It disables
its owner and occupies the shared service slot until completion. Closing the
owner detaches it, disposes its callback, and lets queued requests continue.
The native control supports password, numeric and multiline styles; URL/email
flags are hints with no special desktop keyboard. Password plus multiline is
unsupported. A nonzero `max_len` limits the accepted UTF-8 bytes: an over-limit
entry stays open for correction rather than truncating a Unicode character.
Embedded NUL or malformed UTF-8 requests fail. Native multiline replies retain
Windows CRLF line endings. Run `zig build build-win32-text` to compile without
opening windows, or `zig build test-win32-text` on a coordinated desktop.
The latter covers text selection/cancellation/owner close and synthetic
`WM_IME_*` strings, not real installed IME candidate selection. Interactive
testing with an installed IME and cross-monitor DPI changes remains necessary.

`automation().describeHit(x, y, buffer)` follows native child stacking and
ancestor clipping, returning `canvas layer N`, a native kind and hexadecimal
element ID, `window`, or `nothing`. Coordinates are client points.
`automation().snapshot(path, scale)` writes a PNG reconstruction of the client:
retained premultiplied canvas pixels and native controls painted through
`WM_PRINT`/`WM_PRINTCLIENT`, composed in HWND order with nested clipping.
It excludes the window frame, menus/popups in separate windows, desktop
occlusion, DWM effects and hardware surfaces that do not support native print
messages. It is not a screenshot of the final desktop compositor.
Null scale uses current physical client pixels; an explicit positive scale
is pixels per point. Minimized windows, pending/failed canvas uploads,
invalid dimensions/scales, destroyed owners and PNG write failures return
`SnapshotFailed`. Capture does not pump the event loop; allow scheduled
presentation to finish before calling it. Windows Imaging Component encodes
the PNG; the renderer links `windowscodecs`, `ole32` and `uuid` from the SDK.

Unchanged canvas layers and damage outside their visible slices are skipped.
Each scheduled paint fully redraws its bounded slice, preserving transparency
and command ordering; geometry, DPI/settings changes, exposure and lost targets
use that full fallback. Content/revision changes still use `CanvasDamage`.
Slices beyond its finite damage-history extent redraw on each present.
Direct2D target loss recreates the target
and retries presentation, with a bounded retry budget for an idle window.
Minimized windows retain their scene until restoration.

Win32 `Options.dark` is an explicit per-window preference: `false` uses Windows
system colors, `true` uses fabrum's dark palette. It is not an automatic
light/dark system preference. This matches AppKit's explicit Aqua/Dark Aqua
choice; GTK's `true` instead sets the toolkit's process-wide prefer-dark setting,
while `false` leaves GTK's existing setting alone. Win32 changes no global setting.
Windows high contrast overrides either preference with system colors. Text
fields, lists and labels use matching window text/background colors in high
contrast, independently of the button-face color. Settings, theme and system-color
notifications re-query accessibility/colors, refresh native fonts and request a
drawn frame without replacing controls or moving focus.

Window, scroll-document and dialog backgrounds and native text surfaces follow
the palette. Dark checkboxes/radios use documented per-HWND classic styling so
their text colors remain readable. Push-button faces, dropdown frames, sliders,
progress, menus and scrollbars retain system-painted chrome; this is not complete
native dark-mode skinning. Title bars request the documented
[`DWMWA_USE_IMMERSIVE_DARK_MODE`](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/apply-windows-themes)
hint; unsupported Windows versions keep their normal frame. No private APIs,
ordinals, registry writes or process-wide dark-mode switches are used.
[`WM_CTLCOLORBTN`](https://learn.microsoft.com/en-us/windows/win32/controls/wm-ctlcolorbtn)
cannot recolor native push-button faces.

`zig build test-win32-palette` tests color policy without a desktop.
`zig build build-win32-theme` compiles the desktop regression;
`zig build test-win32-theme` runs it. It checks simultaneous light/dark windows,
native text colors, focus and GDI lifetime over 25 refresh/dialog cycles. A local
per-window automation seam injects high-contrast color transitions and an 18-point
dialog font; no user/system settings change. The test checks a 200-line dialog
against the monitor work area, scrolls its body, and verifies all 60 responses
in a many-button dialog remain reachable by scrollbar and focus. DPI notifications run on the
same monitor. Real system theme/high-contrast changes, physical monitor transitions,
older-OS DWM fallback and final desktop appearance remain manual checks.

`zig build test-win32-rendering` checks uploaded canvas pixels, translucent
overlays, native/canvas stacking, layer removal, resize, minimize/restore and
recovery from injected target loss. It also runs a same-monitor DPI notification
check; physical cross-monitor DPI transitions, actual driver loss and final
desktop composition still need manual validation. This regression is included
in `zig build test-windows`.

Native scrolling containers clip a document containing both native controls
and drawn canvas layers, including nested containers. Scrollbars use the
available client area and clamp offsets when content or viewport sizes change.
Wheel input respects Windows scrolling settings and passes to the enclosing
container when an axis is disabled or its boundary is reached. Run
`zig build test-win32-scrolling` for the native scrolling regression; it is
also included in `zig build test-windows`.
Canvas HWNDs and bitmaps cover only the document's intersection with every
ancestor client rectangle. Native widgets remain in document coordinates;
rendering and input translate the visible slice origin at device pixel
precision. Bitmap allocation therefore depends on the viewport rather than
the document extent, including nested scroll views.
Win32 clamps native child positions to signed 16-bit coordinates. Beyond a
nearby scroll anchor the host rebases direct native children while retaining
logical frames and scroll offsets. Layer origins include this rebase; caret
and candidate placement converts logical document pixels by subtracting the
layer origin, then mapping the layer HWND to the destination HWND.

`zig build test-win32-capture` checks a two-million-point document, nonzero scroll
translation, bounded allocation, unchanged/changed scene redraws, far-document
native geometry/hits/pixels beyond the damage-history extent, hit stacking,
PNG native/canvas composition, scale/errors and injected recovery. Compile
without a desktop with `build-win32-capture`, `build-win32-rendering` and
`build-win32-scrolling`. For manual verification, move the window between
monitors with different DPI, scroll both nested axes and inspect native/drawn
alignment and clipping; minimize/restore and resize at a nonzero offset. Real
driver resets and final desktop composition remain manual checks; injection
exercises the target recreation path without changing machine settings.

Consumer executables must embed a Windows compatibility manifest declaring
Windows 8 or later support, Common Controls v6 and PerMonitorV2 DPI awareness.
The examples use [`src/app/platform/win32/windows.manifest`](../src/app/platform/win32/windows.manifest):
set `exe.win32_manifest = dependency.path("src/app/platform/win32/windows.manifest")`
in a consumer build, where `dependency` is its `b.dependency("fabrum", ...)`.
Compatibility declarations permit
the host's layered child canvas to compose drawn content with native controls.

### Accessibility

Drawn content is in the UI Automation tree of the window (hybrid-design §23).
Narrator and Accessibility Insights read it. The code is `win32/a11y.cpp`. It
is a COM bridge only. The tree and the actions are in Zig.

- The base canvas (layer 0) answers `WM_GETOBJECT` with a fragment root. Its
  fragments are the drawn nodes. The first query turns the tree on, and the
  first frame after it makes the nodes. The root returns the window's own
  provider as its host, so the properties of the window stay.
- Native child windows are not fragments. UI Automation finds them through the
  window hierarchy, so they are siblings of the drawn fragments: a client sees
  the drawn nodes and the native controls in the order of the window hierarchy,
  not in document order.
- A node has the control type of its role (button, check box, slider, edit,
  hyperlink, list, list item, text, and so on), a name, help text, enabled
  and keyboard focusable. A heading has its level. A row has the position and
  the size of its set. The help text is "3 of 200" for a row.
- Patterns: Invoke (a node with `press`), Toggle (check box, switch), Value
  (a text value, read only), RangeValue (a number: a slider can be set, a
  progress bar is read only), SelectionItem (radio, tab, selected rows),
  ExpandCollapse and ScrollItem. A pattern is only there when the node can do
  it. Disabled nodes refuse their actions.
- Text has no Text pattern yet. A paragraph is a text element with its whole
  text as the name, and each link is a hyperlink element. Narrator reads it
  by the name. A client cannot move by word or line inside it.
- Events: structure changed (children invalidated) when nodes come, go or
  move; property changed for the name, enabled, toggle state, selection,
  expand state and values; and focus changed. They go out only when a client
  listens (`UiaClientsAreListening`).
- Focus: the base canvas has keyboard focus while a drawn node is focused. The
  root answers `GetFocus`. `SetFocus` of a fragment focuses the canvas and
  calls the `focus` action.
- Threads: all objects ask for COM threading, so UI Automation calls them on
  the UI thread, one at a time. Each fragment holds a shared state with a copy
  of the nodes, not pointers into the frame. A fragment of a node that is gone
  returns `UIA_E_ELEMENTNOTAVAILABLE`. The mutex is never held across a call
  into Zig or UI Automation.
- Bounds are screen pixels: the window point times the DPI scale of the window,
  moved by the client origin of the window. A hit test finds the last node in
  document order that holds the point.

`zig build test-win32-a11y` runs `test/native_win32_a11y.zig` (needs a
desktop). A UI Automation client in `test/win32_a11y_probe.cpp` runs on a
worker thread and uses `IUIAutomation`: it finds elements by name, reads the
properties, uses Invoke, Toggle and RangeValue, sets focus, hit tests a point
and finds a native text field beside the drawn nodes. `build-win32-a11y`
compiles it on any machine. Nothing here has run on Windows yet (see the work
item FW-016).

### Win32 manual checklist

These checks need a Windows machine. No CI runner and no Mac can run them.
Mark each line with the date, the Windows build and the result when you run it.

Installed input methods:

- [ ] Add the Microsoft Japanese IME. Type "nihon" in a native text field. Check
  the preedit, the candidate list and the commit of "日本".
- [ ] Do the same in a drawn editor. Check the underlined preedit, the cursor
  inside it and the replacement of a selection.
- [ ] Add the Microsoft Pinyin IME. Type "zhongwen" in a native field and in a
  drawn editor. Pick the second candidate with the number key.
- [ ] Press Escape during composition. Check that the text before the
  composition stays.
- [ ] Scroll a drawn editor that has a long document. Start a composition. Check
  that the candidate window sits below the caret. Scroll during the composition.
- [ ] Put the editor in a native scroll view. Repeat the scroll check.
- [ ] Move the window to the edge of the screen. Check that the candidate window
  stays on the screen.

Monitors with different scale:

- [ ] Set one monitor to 100% and one to 150%. Drag the window from one to the
  other. Check the size of the window, the fonts, the controls and the sharpness
  of the drawn text.
- [ ] Do the same with a scroll view that holds native controls, scrolled to the
  middle. Check that the native and drawn content stay aligned.
- [ ] Open a message dialog, a text dialog and a popup menu on each monitor.
  Check the size and the place.
- [ ] Change the scale of one monitor in Settings while the window is open.
- [ ] Start a composition, then move the window to the other monitor. Check the
  candidate window.

Appearance:

- [ ] Turn on a high contrast theme. Check text fields, labels, switches, search
  fields, spinners and drawn text. Turn it off again.
- [ ] Open one window with `dark = true` and one with `dark = false`. Check all
  widget kinds. Check the title bar.
- [ ] Check the switch and the spinner in both themes. Check that the clear
  button of a search field is readable.
- [ ] Check rich text in a drawn paragraph: italic, bold, a link, a background
  and an underline. Check that the glyphs sit on one baseline.

Accessibility (Narrator and Accessibility Insights): the exact steps are in the
work item FW-016.

- [ ] Run Narrator on a window with drawn widgets. Check the name, the role and
  the press of a drawn button.
- [ ] Open Accessibility Insights for Windows, point at a drawn button and check
  the control type, the name, the bounds and the Invoke pattern.
- [ ] Read a rich text paragraph and its link.
- [ ] Check that Narrator follows the focus when you press Tab.

### Windows validation and font lifetime

Run `zig build test examples`, `zig build test-windows`, and
`zig build check-win32-policies` before handing off Windows changes. The desktop
suite is sequential; do not run another GUI fixture alongside it. Build the
documented consumer with
`zig build --build-file test/compile/guide_project/build.zig -Dplatform=native`.
For Direct2D without the built-in window host, use
`zig build test examples -Dplatform=none -Ddirect2d=true`.

The font-refresh regression previously treated `GetObjectType(old_font) == 0`
as proof of disposal. That is not a valid lifetime oracle on the validation
machine: an isolated 20,000-cycle create/read/delete probe saw successful
`DeleteObject`, unreadable retired `LOGFONT` data and zero net GDI objects,
while `GetObjectType` still classified almost all retired handles as fonts.
Run `zig build test-win32-fonts` to reproduce without a Fabrum host or windows.
This probe is also part of `test` on Windows. It requires deletion to succeed
and retired data to be unreadable; it does not require a particular stale type
result. The theme fixture checks readable fonts before replacement/disposal,
all child borrowers using the readable replacement, retired data becoming
unreadable, and bounded GDI counts across 25 alert and 25 text-dialog cycles.
These checks preserve the resource-lifetime assertions instead of classifying
a stale handle as a live object.

The current validation environment has one 1920×1080 monitor at 100% scale and
English UK/Canada input profiles using the US keyboard layout. No physical
mixed-DPI transition or real composition-IME candidate interaction has been
validated there. The automated IME tests inject composition messages and query
IMM candidate placement at near/far scroll offsets; DPI tests send local
notifications at the current DPI. Neither substitutes for those manual checks.

## AppKit (macOS)

`-Dplatform=native` on macOS. Links AppKit, Core Graphics, Core Text, Core
Foundation and UniformTypeIdentifiers; the Objective-C half is
`src/app/platform/appkit/shell.m`.

- **`appkit.App(Root)`** runs a root component in an `NSWindow` whose
  content is fabrum's host view. It owns the runtime, the canvas's renderer
  and the native backend, and turns what AppKit reports into frames,
  pointer input, focus moves and native events. `appkit.AppWith(Root,
  Renderer)` takes another renderer for `.cg_context` surfaces.
  - `init(self, gpa, io, props, window: appkit.Options, options:
    InitOptions)`. `Options`: `title`, `width`, `height`, `min_width`,
    `min_height`, `dark`. `title` is a sentinel-terminated string; the
    defaults are 800 by 600 points, a 320 by 240 minimum, and `dark = false`.
    `InitOptions`: `provide` (root values),
    `context` (layout capacity), `watchdog_ms` (Debug budget per update and
    view, 16 ms by default; `0` or `null` disables it),
    `on_terminate` (called once when this window is torn down, after its
    runtime tasks have been canceled and joined; shared application services
    must outlive the other windows).
  - `run()` opens the window and runs the event loop; it never returns.
  - `runtime`, `viewport`, `handleOf(id)` (the `NSView` behind a native
    element, for automation), `mouse(...)` and `activate(...)` for scripts
    that feed input in process.
- **Canvas:** `fabrum.render.Quartz`, drawing into `CGContext`s in canvas
  layers (`NSView`s) stacked with the native controls in paint order. Core
  Text measures the drawn text as the native controls' is.
- **Scroll views:** the classic scrollers (a mouse is attached, or the
  system always shows scroll bars) take width from the clip view. The
  backend reports that width (`Backend.VTable.scrollerWidth`), and the
  content of a vertical scroll view is laid out inside the rest. Text in a
  list then wraps where the user sees it. Overlay scrollers take no width.
  The width stays reserved when the content is short and the scroller is
  hidden: this keeps the layout from changing when a scroller shows. The
  host runs a frame when the system changes the scroller style.
- **Controls:** the common set, plus `appkit.widgets.levelIndicator`
  (`NSLevelIndicator`). Menu items go in the menu bar (`NSMenu`); alerts
  are `NSAlert` sheets. Toolkit-only controls also require a native runtime
  backend: `levelIndicator` returns `error.NoNativeBackend` in a drawn
  harness or custom runtime without one. Check `ui.hasNativeWidgets()` and
  choose a common control as a fallback. Using the AppKit namespace on
  `none` is a compile error; guard it with `platform.kind`.
- **Services:** `message` and `confirm` (`NSAlert`), `menu` (`NSMenu`
  popup), `openFile` and `openDirectory` (`NSOpenPanel`, filtering files by
  extension through `UTType`), the clipboard (`NSPasteboard`), `quit` and
  `close` (subject to the application's last-window policy). No `editText`: drawn fields take
  keys. `shouldClose` is asked from `windowShouldClose:` and
  `applicationShouldTerminate:`.
- **`appkit.automation`:** what debug scripts do to a running app in
  process, without the system's event stream: `runOnMain`, `quit`, `close`,
  `usePrivateClipboard`, `clipboardText`, `answerFileChooser`, `snapshot`
  (the window's content as a PNG, at a scale, working while the screen is
  locked), `windowNumber`, `click`, `typeText`, `mark`, `commit`,
  `fieldText`, `newline`, `slide`, `select`, `step`, `scrollTo`, `tab`,
  `answerAlert`, `answerPopup`, `chooseMenu`, `resize`, `describeFocus`,
  `describeHit`, and `windowClick` and `windowKey`, which send events
  through the window (only while the session is unlocked). The Kitchen's
  script is built on these. `WindowAutomation` also has `postKey` (a key
  with modifiers), `imeMark`, `imeInsert`, `imeUnmark`, `imeRanges`,
  `imeRect` (the `NSTextInputClient` calls of the canvas), `sendAction` and
  `menuEnabled`.

### Accessibility

Drawn content is in the accessibility tree of the host view (hybrid-design §23).
The tree is off until a client asks. The first query of `accessibilityChildren`
(or VoiceOver running at the start) turns it on. The next frame builds it, and
the shell posts `AXLayoutChanged`.

- The host view returns the drawn elements of the window, with each native
  view where the tree has its placeholder, in document order. A native scroll
  view's document view returns the elements inside it (the rows of a list).
  Canvas layers are not elements.
- An element (`FabrumAXElement`) has a role, a label, a value, a frame in screen
  points, and the actions press, increment, decrement, set value and focus.
  Roles: `AXButton`, `AXStaticText`, `AXHeading` (the value is the level),
  `AXLink`, `AXCheckBox` (a switch has the `AXSwitch` subrole), `AXRadioButton`,
  `AXSlider`, `AXProgressIndicator`, `AXTextField`, `AXIncrementor`,
  `AXPopUpButton`, `AXList` (rows are `AXGroup` with `AXListItem`), `AXMenu`,
  `AXMenuItem`, `AXImage` and `AXGroup`.
- `accessibilityHitTest:` finds the element at a point. `accessibilityFocusedUIElement`
  gives the drawn focus.
- Notifications: `AXLayoutChanged` when nodes come or go, `AXValueChanged`
  for a node that changed, and `AXFocusedUIElementChanged` for focus.
- A row of a list has `accessibilityIndex`, `accessibilityRowCount` for a list, and the
  help text "8 of 100". AppKit has no standard row count attribute for a plain list.
- `WindowAutomation` has `accessibilityEnable`, `accessibilityDump` (the tree, as
  the `NSAccessibility` API of the host view reports it), `accessibilityPerform`,
  `accessibilityHit`, `accessibilityFocused` and `accessibilityNotifications`.
  `zig build test-appkit-a11y` runs `test/native_appkit_a11y.zig` in a window
  (needs a desktop).

### Keys and input methods

Native controls keep their own keys. The canvas view (layer 0) takes keys only
while a drawn element has focus, because then it is the first responder.

- **Keys.** The view sends each key press, repeat and release to
  `Runtime.key`. It sends the key code, the character without modifiers and
  the modifiers. Tab, Space and Return are not special in the view. The
  runtime handles them as on the other platforms. Space and Return click the
  focused drawn element on release. Tab with no drawn focus still moves
  focus.
- **Drawn text input.** The canvas view is an `NSTextInputClient`. A key that
  types text goes first to `interpretKeyEvents:`. The input method calls
  `insertText:` for a commit and `setMarkedText:` for a pre-edit. The view
  sends them to `Runtime.textInput` as `TextInput.commit` and
  `TextInput.preedit`. A key that is a command (arrows, Backspace, Return,
  Tab, Escape, function keys, and keys with Command or Control) goes first to
  the runtime and its `Keymap`. While a composition is open, all keys go to
  the input method.
- **The document of the input method.** The view tells the input method only
  about the marked text. `markedRange` and `selectedRange` are in UTF-16
  units of that text. The pre-edit cursor goes to the runtime as a UTF-8 byte
  range. The input method cannot read the text around the caret, so it has no
  reconversion. An explicit `replacementRange` is ignored.
- **Candidate window.** `firstRectForCharacterRange:` gives the drawn caret
  (`ui.textGeometry`) as a rectangle in screen coordinates, for any range. The
  view asks the input method to update this rectangle after each frame.
- **Lost composition.** After each frame, the view ends a composition when the
  drawn text input loses focus, or when the runtime changes the text under
  it. `unmarkText` commits the marked text as it is. An empty `setMarkedText:`
  and Escape cancel it.
- **Edit menu.** The default Edit menu sends `copy:`, `cut:`, `paste:`,
  `selectAll:`, `undo:` and `redo:` to the first responder. The canvas view
  answers them for a drawn text input as `EditCommand`s. For drawn text
  selection (see "Selecting text" in `app.md`), it answers `copy:` and
  `selectAll:`. The view validates the items: Copy needs a drawn text input
  or a selection. Select All is always on. Cut, Paste, Undo and Redo need a drawn text
  input. With a native field in focus, the field answers them.
- **Not built.** A raw key mode for an element that wants every key. The
  runtime gives the key to `Focus.on_key` first, so a terminal grid can use
  that. Reconversion and the surrounding text for the input method. Selectors
  that the `Keymap` does not know (for example Control-D).

Tests: `zig build test-appkit-input` posts real `NSEvent` keys through the
window and calls the `NSTextInputClient` methods of the canvas. It covers a
drawn editor (typed text, marked text, commit, cancel, `unmarkText`, caret
rectangle, Backspace), the Edit actions and their validation, a drawn
focusable element (Space and Return), a drawn selection (Cmd+A, Cmd+C), and a
native field that keeps its keys. It is part of `zig build test-windows`. The
test window is not the key window, so the test sends the actions along the
responder chain itself.

Manual check with a real input method (open, needs a person at the screen):

- [ ] Add the Japanese input source (Kotoeri, "Hiragana") in System Settings.
  Run an app that has an `app.drawn.textEditor` and a native text field. The
  test program closes its window by itself, so do not use it.
- [ ] Click in the drawn editor. Type "nihon". Check the underlined marked
  text "にほん" inside the editor.
- [ ] Check that the candidate window opens at the drawn caret, below the
  line of text, and follows it when you type more.
- [ ] Press Space to convert, Return to commit. Check that the editor shows
  "日本" and no marked text stays.
- [ ] Type "nihon", press Escape. Check that the marked text goes and the
  text before it stays.
- [ ] Type "nihon", then click in a native text field. Check that the marked
  text does not move to the field and the drawn editor shows no marked text.
- [ ] Scroll the window so the editor moves. Type "nihon". Check that the
  candidate window is at the new caret place.
- [ ] Press Cmd+C, Cmd+X, Cmd+V, Cmd+Z in the editor. Check the Edit menu
  items are enabled, and that they are disabled when a drawn button has focus.

```zig
// Counter is the component from getting-started.md.
pub const Gui = appkit.App(Counter);

pub fn main(init: std.process.Init) !void {
    const gui = try init.gpa.create(Gui);
    try gui.init(init.gpa, init.io, .{}, .{ .title = "Gallery", .width = 800, .height = 480 }, .{
        // root values every view and update can `use`
        .provide = &.{ .of(&services), .of(&icons) },
        // tasks have finished unwinding; domain services can now shut down
        .on_terminate = .{ .ctx = &services, .call = shutdown },
    });
    gui.run();
}
```

## GTK 4

`-Dplatform=gtk` anywhere GTK 4 is, and `native` on Linux. Links `gtk4`
through pkg-config, which brings Cairo and Pango; the C half is
`src/app/platform/gtk/shell.c`. With Homebrew's GTK on macOS, Homebrew's
`pkgconf` must be first on `PATH` so the `.pc` files' private requirements
resolve.

- **`gtk.App(Root)`** and `gtk.AppWith(Root, Renderer)` (for `.cairo`
  surfaces) have the same shape as AppKit's: a `GtkWindow` whose content is
  fabrum's base canvas (a `GtkDrawingArea`) under a `GtkFixed` holding GTK's
  widgets and the canvas layers above them. The runtime's keymap is
  `.linux`.
- **Canvas:** `fabrum.render.Cairo`, with text set by Pango in the toolkit's
  font family, so drawn text measures like the labels beside it.
- **Controls:** the common set. Menu items go in a menu bar; alerts are
  `GtkAlertDialog`s.
- **Drawn text input:** when the canvas has focus and a drawn text input is
  focused, keys go to a `GtkIMContext` first. It gives the commit and the
  pre-edit (`TextInput.commit` and `.preedit`) and gets the caret place, so
  candidate windows open beside the caret. Keys that it does not take go to
  `Runtime.key` as `KeyEvent`s, with the text that the key types.
- **Services:** `message`, `confirm`, `menu` (`GtkPopoverMenu`), `openFile`
  and `openDirectory` (`GtkFileDialog`), the clipboard (`GdkClipboard`;
  reading is asynchronous), `quit` and `close` (subject to the application's last-window policy); no `editText` either. `shouldClose` from `close-request`.
- **`gtk.automation`:** the in-process subset of AppKit's (`runOnMain`,
  `quit`, `snapshot`, `click`, `typeText`, `fieldText`, `newline`, `slide`,
  `select`, `step`, `scrollTo`, `tab`, `answerAlert`, `answerPopup`,
  `answerFileChooser`, `chooseMenu`, `resize`, `describeFocus`,
  `describeHit`), and some read-backs for the Linux checks: `widgetInfo`
  (the place of a native widget and whether a label ends with an ellipsis),
  `widgetFont`, `contentInfo` (the content's place, the scale, the canvas
  draw count and time) and `composing`.

For targeted automation, borrow `application.window(Root, id)` and call
its `automation()` method. Operations such as resize, snapshot and dialog
answers use that window; native control actions still take the control
handle. Keep these borrowed values within the window's lifetime.

`zig build test-windows` runs the native integration checks, opening real
windows and testing input isolation, close/quit guards, pending dialog
replies and task cancellation. Use `-Dplatform=gtk` for GTK; the usual
`zig build test` needs no visible windows.

### GTK 4 on Linux: what is checked

`tools/linux/validate.sh` runs the GTK platform in the Linux container (see
[development.md](development.md)) and prints one table. It builds
`test/gtk_linux_fixture.zig`: one window with native controls and a drawn text
editor. The fixture prints its state, and the place of each control, as
`STATE` lines. The script sends real input from outside the process and waits
for the state to change. Each check runs at scale 1 and at scale 2.

The container has GTK 4.14.5, Xvfb, Weston 13, sway 1.9 (the headless
wlroots back end), ibus 1.5.29 and `pyatspi`.

| Check | X11 (Xvfb) | Wayland (sway) | Wayland (Weston) |
|---|---|---|---|
| A long label ends with an ellipsis in its frame | pass | pass | pass |
| A wrapping label stays in a short frame | pass | pass | pass |
| Label font equals button font | pass | pass | pass |
| Window scale equals `GDK_SCALE` or the output scale | pass | pass | pass |
| Snapshot has the size of the window at that scale | pass | pass | pass |
| Native and drawn borders line up and are equally thin (screen capture) | pass | not run | not run |
| AT-SPI tree has the roles and names of the controls | pass | pass | pass |
| Click a button | pass | pass | no input device |
| Type in a native text field | pass | pass | no input device |
| Tab moves focus between native and drawn controls | pass | pass | no input device |
| Type in the drawn editor, Backspace | pass | pass | no input device |
| Wheel scrolls a native scroll view | pass | pass | no input device |
| Drag a slider | pass | pass | no input device |
| IME pre-edit and commit in a native text field (ibus) | pass | pass | no input device |
| IME pre-edit, commit and cancel in the drawn editor (ibus) | pass | pass | no input device |
| A whole-layer redraw costs little | pass | pass | pass |

How each part works:

- **X11 input** comes from `xdotool` through the XTEST extension. It has no
  window manager, so the window is at the origin of the screen.
- **Wayland input in sway** comes from `wtype` (the keyboard) and from
  `tools/linux/validate/vptr.c`, a small client for the wlroots virtual
  pointer protocol. Headless sway has no input device, so the seat has no
  pointer until `vptr` makes one. `wtype` makes a new virtual keyboard for
  each call, and the seat sends the window a leave and an enter each time. So
  one call types a whole IME sequence, with pauses between the keys.
- **Wayland input in Weston** is not possible. Headless Weston 13 shows no
  `wl_seat`, no virtual pointer and no virtual keyboard
  (`.tools/validate/weston-x*/weston-protocols.txt`). The Weston runs check
  layout, scale and AT-SPI only, and the script reports the input checks as
  `SKIP`.
- **IME** uses `ibus-daemon` and a test engine in
  `tools/linux/validate/ibus_engine.py`. Letters make a pre-edit, Space
  commits `日本`, and Escape cancels. No installed IME is needed. The engine
  commits from the main loop after it returns from the key event: a commit
  from inside the key handler gave an `IBUS-WARNING` and no commit with ibus
  1.5.29. A real engine (Anthy, Pinyin) is not tested.
- **Scale** is `GDK_SCALE=2` on X11 and an output scale of 2 on Wayland. The
  check reads a screen capture on X11: the left border of the native entry and
  the left border of the drawn editor start in the same pixel column, and are
  1 pixel wide at scale 1 and 2 pixels wide at scale 2. Drawn content is
  sharp. A `GtkSnapshot` of the window is not a proof: it draws the canvas at
  scale 1 and scales it. Snapshots are in `.tools/validate/<backend>-x<scale>/snapshot.png`.
- **AT-SPI** runs `tools/linux/validate/atspi_dump.py` against the window.
  Buttons have the role `push button` and their label as name. Labels have
  their text as name. The text field, the slider and the scroll view have
  the roles `text`, `slider` and `scroll pane`. The text field and the slider
  have **no accessible name**, because the native specs have no label option.
  The tree is in `atspi.txt`. Drawn content has its own checks (see "Accessibility" below).
- **Redraw:** `fabrum_gtk_damage_layer` redraws the whole layer. A draw of the
  400 by 420 fixture costs about 0.2 ms with the Cairo renderer in software.
  The check fails over 40 ms. Partial damage is not needed yet.

Gaps that the checks found, and that are fixed:

- **A press on empty space reached no drawn content.** GTK 4.14 picks the
  `GtkFixed` of the host where no widget is. The host looked for a canvas
  inside it and found none. Now that place is the base canvas.
- **Tab skipped native text fields.** `GtkEntry` and `GtkSpinButton` hand
  focus to the `GtkText` inside them and are not focusable themselves. The
  focus order now uses that inner widget.
- **A drawn text input got no keys and no IME.** The shell sent only Tab,
  Space and Return. It now sends all keys and the input method's text (see
  "Drawn text input" above). Space and Return click the focused drawn element
  on release, as the runtime documents.
- **A wrapping label in a frame shorter than its text overflowed the frame.**
  `GtkFixed` gives a child at least its minimum height. The label now has a
  line limit that fits its frame, with an ellipsis. The shell lifts the limit
  while it measures. A one-line label already ended with an ellipsis on Linux.
- **The label font** equals the button font on Linux (the same Pango font
  description). The smaller font seen on macOS is not reproduced.

### Accessibility

Drawn content is in the AT-SPI tree of the window (hybrid-design §23). Orca
and other screen readers read it.

**How it works.** GTK 4.14 gives the Action interface of AT-SPI to widgets
only. So each drawn node is a small widget that draws nothing (`FabrumNode` in
`gtk/shell.c`). The widget is a child of the node that holds it, or of the
base canvas. The base canvas is a `FabrumCanvas`: a drawing area that places
these children at their frames. GTK makes the AT-SPI objects from the widget
tree. The nodes are `can-target = false`, so they take no input.

- The first query of a client on the canvas turns the tree on
  (`get_first_accessible_child`). The first frame after it makes the nodes.
  GTK tells the client when the nodes come, move or go.
- A node keeps its widget while its ID lives. Each frame with a diff updates
  the widgets from the tree. A node that changes its role gets a new widget,
  because GTK does not allow a role to change.
- Roles: `button` is a push button, `checkbox` a check box, `switch` a
  switch, `slider` a slider, `progress` a progress bar, `text_input` a text
  box, `heading` a heading, `text` a label, `link` a link, `list` a list,
  `list_item` a list item, `image` an image, `tab`, `menu`, `menu_item`,
  `dialog`, `group` and `popup_button` (a combo box).
- The label is the accessible label. A number value is `value-now`,
  `value-min` and `value-max`. States are checked, selected, expanded,
  disabled and busy. A heading has its level.
- **Text.** A text, a heading and a text input implement `GtkAccessibleText`
  (GTK 4.14). A paragraph answers the Text interface with its whole text.
  A link of rich text is a child node with the role `link`. The text has no
  ranges for links, no attributes and no character geometry.
- **Value.** A slider, a spin button and a progress bar implement
  `GtkAccessibleRange`. A client that sets the Value interface calls the
  handler of the node (`set_value`).
- **Actions.** Each node has the GActions `fabrum.press`, `fabrum.focus`,
  `fabrum.increment`, `fabrum.decrement` and `fabrum.scroll-into-view`. A
  node enables the ones that its core node has. AT-SPI lists them as actions
  of the node, and `doAction` runs them through `Runtime.accessibilityAction`.
- **Focus.** The focused node has real GTK focus. GTK 4.14 has no public call
  to send a focus change of a custom accessible, so the node must be the GTK
  focus widget for the focus event to go out. The keys that reach a node go
  to the base canvas, as the node counts as layer 0. The focus moves only if
  GTK focus is in drawn content already. A focus action of a client takes the
  focus from a native widget too. GTK reports a focused node only in an
  active window.
- **Lists.** GTK 4.14 does not export the place in a set to AT-SPI. The node
  has the relations `posinset` and `setsize` for newer GTK, and a
  description: "3 of 200" for a row, "200 items" for a list. A list in a
  native scroll view is a node of the canvas beside the scroll view of GTK.
- **Native widgets** are not spliced into the drawn order. The overlay holds the
  base canvas first and the native widgets after it, so a screen reader reads
  the drawn nodes and then the native widgets. A placeholder has no widget.
  What is inside a native scroll view is a child of the nearest drawn node
  above it, or of the canvas.
- **Older GTK.** The code needs GTK 4.10 (custom `GtkAccessible`,
  `GtkAccessibleRange`, `gtk_at_context_create` is not used). Below 4.14
  `FABRUM_HAS_ACCESSIBLE_TEXT` is not defined: a text node is a label with its
  text as the name, without the Text interface. This path is not tested.
- **Not supported by GTK 4.14:** screen coordinates of the Component
  interface (GTK returns zero), `grabFocus` (use the `focus` action),
  `posinset` and `setsize` attributes.

`WindowAutomation` has `accessibilityEnable`, `accessibilityDump` (the node
widgets, as `gtk role|label|flags|actions`) and `accessibilityPerform` (an
action by label, through the GAction as `doAction` does).

`tools/linux/validate.sh` checks the drawn nodes with the group `drawn`
(`FABRUM_VALIDATE_ONLY=drawn`). It builds `test/gtk_a11y_fixture.zig` and
reads it with `tools/linux/validate/atspi_drawn.py` (`pyatspi`): the roles,
names and interfaces of a drawn button, a check box, a slider, a rich text
paragraph with a link and a list; the text of the paragraph; the row
descriptions; `doAction` on a button, a check box and a link; a number set
through the Value interface; and a focus action. On X11, sway and Weston.
On Wayland a window that is not active gives no focused state: the check is
skipped and the action only has to work. The steps for Orca are in the work
item FW-016.

Not covered: a real IME with candidate windows, a real Linux desktop
(a window manager, a compositor with text-input-v3), a mouse hover, keyboard
navigation inside `GtkDropDown` and `GtkSpinButton`, X11 with a real window
manager (focus and decorations), and Wayland in Mutter or KWin.

## `none`: the app's own host

`-Dplatform=none`. No window, no toolkit, nothing linked, so it builds for
any target. The program is the host: it owns the loop, the clock, the pixels
and where input comes from. This is what a VNC server showing a fabrum
interface over a remote screen, an overlay drawn into a game's frames, an
e-reader's toolkit and a test rig use.

### The host contract

The runtime is single-threaded: call it from one thread. Other threads only
post messages (`Runtime.poster()`), or task progress through a
`Task.Progress(P)` handle. These wake the host through the
`app.Platform` it passes in `Options.platform` (one function,
`requestFrame`, which must be thread-safe).

1. **Make the runtime** with the renderer's text: `app.Runtime(.{ .Text =
   Renderer.Text })`, with no `native` backend, and the look of drawn widgets
   in `Options.theme` (a translucent `window_background` makes an overlay).
   Describe the host in `Options.capabilities` (a touch screen without hover,
   no animation, a grayscale panel, an on-screen keyboard), give it
   `Options.services` for what it does beyond the viewport (each optional),
   and `Options.keymap` if its users expect another platform's editing keys.
2. **Feed input** as it arrives, in the viewport's points from its top left:
   `rt.mouse(event)` for pointer moves, buttons, long presses and scrolling
   (with the gesture's phase from a trackpad), `rt.key(event)` for keys (with
   the text they type, if the host knows it), `rt.textInput(input)` for text
   committed without keys (an input method, a system keyboard's result).
   Each returns whether the app took the event; pass on what it didn't.
   Hosts that mix drawn and native scrolling can use `rt.mouseResult(event)`:
   `handled` has the same meaning as `mouse`, while `scrolled` reports whether
   a drawn scroller absorbed any wheel delta. Forward a wheel event to a native
   ancestor when `scrolled` is false, even if painted content handled the pointer.
   - A pointer event is taken when the pointer is over something of the app
     (anything but the root that paints or takes a press there), for the
     rest of a press that began over one, and when a wheel scrolled
     something. `rt.cancelPointer()` ends a press the host lost.
   - Focused drawn elements take keys; an unconsumed unmodified Return
     can also activate a drawn default button without focus. Pressing
     something that takes focus gives it; pressing nothing of the app's
     clears it; `rt.focusMove` moves it from the host.
   - `app.platform.none.keyFromX11Keysym` and `textFromX11Keysym` map RFB
     (VNC) keysyms to keys and the text they type.
3. **Run a frame** when `rt.nextFrame()` says so: null when nothing is due
   (wait for input or a post), or the time the next frame is due (a timer, a
   caret blink, an animation); a time at or before now means as soon as
   possible. `rt.frame(Root, props, viewport, now)` takes the host's clock
   and returns the render commands.
4. **Take what changed**: `rt.damage()` gives the regions that changed since
   the host last asked (the whole viewport the first time and after a
   resize), in whole points, and `rt.refresh()` how to show them:
   `interactive` during a drag or a scroll, `content` otherwise, `page`
   when the app asked. E-ink hosts map these to fast, quality and full
   updates; others ignore them. No regions: nothing to redraw.
5. **Draw** the commands into the host's pixels, redrawing only the damage:
   `fabrum.layout.draw(&renderer, rt.commands(), .pixels, pixels, damage)`.
   Pixels are premultiplied RGBA or BGRA, or opaque `gray8`, at the host's
   scale; outside the damage they are left as they were, inside it the
   renderer clears them first, so a buffer with alpha always holds the
   overlay alone.
6. **Present**: composite the damaged regions over whatever is under the
   overlay, upload them, send them as RFB rectangles, or hand them to the
   panel with the refresh it asked for.

```zig
var rt: app.Runtime(.{ .Text = Renderer.Text }) = try .init(gpa, .{
    .io = io,
    .text_context = renderer.text_context,
    .capabilities = .{ .pointer = .touch, .hover = false, .animation = .none, .color = .gray16, .keyboard = .on_screen },
    .services = host.services(), // dialogs, a system keyboard, quitting: what the host has
});
defer rt.deinit();
while (host.running) {
    for (host.pendingInput()) |input| {
        const taken = switch (input) {
            .pointer => |event| try rt.mouse(event),
            .key => |event| try rt.key(event),
            .text => |text| try rt.textInput(.{ .commit = text }),
        };
        if (!taken) host.passOn(input);
    }
    const now = host.clock();
    if (rt.nextFrame()) |due| if (due.nanoseconds <= now.nanoseconds) {
        const commands = try rt.frame(Root, props, viewport, now);
        const damage = try rt.damage();
        if (damage.len > 0) {
            try fabrum.layout.draw(&renderer, commands, .pixels, pixels, damage);
            host.present(pixels, damage, rt.refresh());
        }
    };
    host.sleepUntil(rt.nextFrame(), host.inputArrives());
}
```

(`host` is whatever the program has; `test/compile/doc_snippets.zig` runs
this loop against a host made of data.) [`examples/headless.zig`](../examples/headless.zig) is a
complete, runnable host that prints instead of drawing, and the Kitchen's
`src/none.zig` draws with z2d or ThorVG as an overlay and as an e-ink
panel, checking the damage against a full redraw at every step.

Before destroying services borrowed by tasks, call `rt.cancelTasks()` to
cancel and join the work; `rt.deinit()` also does this. Cancellation is
cooperative, so a task that ignores it can delay shutdown. Keep the runtime
alive until all posters, service replies and progress producers have stopped.

### Services

`app.platform.Services` is a vtable of what a host does beyond its window.
Every entry is optional; the runtime falls back where it reasonably can:

| Service | Request | Reply | Without it |
|---|---|---|---|
| `message` | `MessageRequest` (`title`, `text`, `kind`, `timeout_ms`) | | a dialog drawn by fabrum, modal; `kind` and timeout ignored |
| `confirm` | `ConfirmRequest` (`title`, `text`, one to three `buttons`, `default`, `kind`) | `IndexReply` (the index, or null) | a drawn dialog; `kind` ignored |
| `menu` | `MenuRequest` (`items`, `at`, `anchor`) | `IndexReply` (the `MenuItem.id`, or null) | a drawn menu |
| `editText` | `TextRequest` (`title`, `initial`, `flags`: url, numeric, password, email, multiline; `max_len`) | `Reply` (the text, or null) | `error.Unsupported`; drawn fields take keys themselves |
| `openFile`, `openDirectory` | `FileRequest` (`message`, `extensions`) | `Reply` (the path, or null) | `error.Unsupported` |
| `openFileData` | `FileRequest` | `FileReply` (a `File` with `name` and `bytes`, or null) | `error.Unsupported` |
| `writeClipboard`, `readClipboard` | text; `Reply` | | a clipboard private to the program |
| `quit`, `close`, `cancelClose` | | | `error.Unsupported` |

`Services.Error` is `error{Unsupported, OutOfMemory, ServiceFailed}`.
`confirm` rejects zero or more than three buttons with `error.ServiceFailed`.
Directory choosers use `FileRequest.message` and ignore its `extensions`.
`openFileData` is for hosts that give no path (the web): the reply has the file
name, without a directory, and all of its bytes. AppKit, GTK and Win32 do not
provide it yet. Their apps use `openFile` and read the path. An app that runs
on the web too calls `openFileData` and falls back to `openFile` on
`error.Unsupported`. A later change can let the native hosts read the file for
`openFileData`.
GTK ignores dialog `kind`; AppKit uses it for the alert style. Hosts must
copy request data they retain after the service call returns.

Replies are thread-safe and may be sent later, from any thread:
`reply.send(text)` copies the text and posts it as a message that borrows
the copy, which is freed after delivery or discard. `IndexReply.send(index)`
posts an index or null. `FileReply.send(file)` copies the name and the bytes
into one block that the message borrows in the same way. Replies require a live runtime, and cross-thread
posting requires its allocator to support concurrent use. A host that can't
do something leaves the entry null. The Kitchen's `EinkServices` in `src/none.zig` is a minimal one (a keyboard
that answers a text entry, a dialog answered with its first button).

### What the runtime needs from the host

| `Runtime.Options` | A `none` host sets |
|---|---|
| `io` | its `std.Io` |
| `text_context` | the renderer's, so text is measured as it is drawn |
| `platform` | an `app.Platform` whose `requestFrame` wakes the loop, if other threads post |
| `theme` | the look of drawn widgets; made high-contrast on a gray display |
| `capabilities` | what the display and input are |
| `keymap` | `.macos`, `.windows` or `.linux` |
| `services` | the table above |
| `context` | a larger `breadth` for long lists |

## The web platform

`-Dplatform=web`, or `native` on `wasm32-freestanding`. A fabrum app runs in a
browser page. The browser owns the page, the event loop and the clock. The
app is one wasm module that owns the runtime. A small script,
`src/app/platform/web/fabrum.js`, loads the module, runs the frames and
forwards the input. The script is an ES module. It has no dependency and
needs no bundler.

`app.widgets` are DOM elements: a `<button>`, `<input>` elements, a
`<select>` and so on, as siblings of the canvas layers (see "DOM controls"
below). Drawn content goes into `<canvas>` layers. A page can ask for drawn
widgets instead (`controls: false`).

### Build and run

`zig build web` installs each web example into `zig-out/web/<name>/`:

    zig-out/web/counter/index.html
    zig-out/web/counter/fabrum.js
    zig-out/web/counter/controls.js
    zig-out/web/counter/text.js
    zig-out/web/counter/services.js
    zig-out/web/counter/input.js
    zig-out/web/counter/counter.wasm

All URLs are relative, so the folder works under any path prefix. Serve it
with any static server. The server needs no special headers. The module uses
one thread and no `SharedArrayBuffer`. The build uses `ReleaseSmall` unless
you pass another `-Doptimize`. The counter is about 240 KB (85 KB with gzip).
There are four examples: `counter`, `form` (one of every control, and a
drawn dialog over them), `long_list` (a virtual list of 10,000 rows in a
scrolling `<div>`) and `transcript` (a selectable chat transcript of rich
text, see "Text on the web"). A fifth, `phone`, has drawn text editors, the
safe area and the on-screen keyboard (see "Text entry on touch devices").

    zig build web
    cd zig-out/web && python3 -m http.server 8000
    # open http://localhost:8000/counter/

The module has no `main`. The root file of a web program exports the app
in a `comptime` block. `examples/counter_web.zig` does this for the same
`Counter` component as `examples/counter.zig`:

```zig
const fabrum = @import("fabrum");
const counter = @import("counter.zig");

pub const std_options = fabrum.app.platform.web.std_options; // logs go to console
pub const panic = fabrum.app.platform.web.panic; // a panic goes to console

comptime {
    fabrum.app.platform.web.exportApp(counter.Counter, .{ .step = 1 }, .{});
}
```

The page starts the module with `start(url, options)`:

```html
<div id="app" style="position: fixed; inset: 0"></div>
<script type="module">
  import { start } from "./fabrum.js";
  start("./counter.wasm", { element: document.getElementById("app") });
</script>
```

`start` returns the `Fabrum` host object. The `element` is the host
element. It takes the input, and the canvas layers and DOM controls are its
children. The
script gives it `position: relative` if it is not positioned, and it sets
`touch-action: none`. Without an `element`, the script makes a full-window
`<div>`.

### What the page does

- **Frames.** The script runs `fabrum_frame` from `requestAnimationFrame`
  only when a frame is due. After each call into the module, it asks
  `fabrum_next_frame`. If the answer is "idle", the script schedules
  nothing: an idle page runs no frames. If the frame is in the future
  (a caret blink, an `ui.after` timer), the script sets one timer.
- **Drawing.** Each canvas layer is a `<canvas>` child of the host element
  with CSS size 100%, and a backing store of `round(size * devicePixelRatio)`
  pixels. Text is sharp at any ratio. A change of `devicePixelRatio` or of
  the host size resizes the canvases and draws everything again.
- **Pointer.** Pointer events (mouse, pen and touch) go to `Runtime.mouse`
  in CSS pixels from the top left of the host. A press captures the pointer.
  A press on a DOM control goes to the control (see "DOM controls").
  A touch that stays 500 ms without moving 10 pixels is a long press. The
  runtime pans scroll containers under a finger, as on other touch
  platforms. `Runtime.cursor()` sets the CSS `cursor` of the host.
- **Wheel.** Line and page wheel units become CSS pixels. The script calls
  `preventDefault` only when a scroll container absorbed the scroll. A wheel
  with Control held is the browser's zoom, and it passes through.
- **Keyboard.** The host element has `tabindex=0`. `keydown` and `keyup`
  become `KeyEvent` values (`KeyboardEvent.key` and `code` map to `Key` and
  `Physical`). A printable key without Control or Command carries its text.
  The script calls `preventDefault` only when the app took the key. When the
  host gets focus from the keyboard (Tab), focus moves to the first drawn
  element. Tab and Shift-Tab then move between drawn elements. Drawn focus
  wraps around, so the keyboard leaves the host only after the
  runtime clears focus (for example with Escape). The exception is the
  hidden text input of a drawn editor: Tab at the end of the chain goes on
  in the page. A better exit comes with
  the accessibility work.
- **Device.** `fabrum_start` takes flags: a coarse pointer (touch
  capabilities, no hover), reduced motion, a dark color scheme (the theme
  of drawn widgets), an Apple device (macOS editing keys), DOM controls and
  inline text entry (see "Text entry on touch devices"). The script reads
  them once at start.

Letter spacing needs the canvas `letterSpacing` property (not all browsers have it). Without it, the script places each character, which loses kerning and shaping.

Not done yet: tasks (FW-015) and images.

### DOM controls

The module's `Backend` (`app.native.Backend`) makes DOM elements through
imports. `web/controls.js` (the `Controls` class) runs them. The wire format
of a spec, a value and a scene is in `src/app/platform/web/wire.zig`.

| `Spec` | Element |
|---|---|
| `button` | `<button>`; a default button has `data-default` |
| `checkbox` | `<label>` with `<input type=checkbox>` and the title |
| `switch` | the same with `role=switch`, drawn as a switch by CSS |
| `slider` | `<input type=range step=any>` |
| `text_field`, `search_field`, `secure_field` | `<input>` of type `text`, `search`, `password` |
| `text_area` | `<textarea>` |
| `stepper` | `<input type=number>` |
| `dropdown` | `<select>` |
| `radio_group` | `<fieldset>` with a `<label>` and `<input type=radio>` for each item |
| `progress` | `<progress max=1>`; without a value, it shows activity |
| `spinner` | a `<div role=progressbar>` with a CSS animation |
| `label` | `<div>`; wraps or is cut by `wrap`; `selectable` allows selection |
| `rich_text` | `<div>` with `<span>` runs and `<a>` links (see "Text on the web") |
| `scroll_view` | a scrolling `<div>` with a content `<div>`, which has its children and canvas layers |
| `menu_item`, `alert`, catalogue | no element yet (FW-006 makes menus and alerts) |

- **Look.** The host has `color-scheme: light dark`. The controls keep the
  browser's own look, in `system-ui` at 14 px. CSS system colors (`Canvas`,
  `CanvasText`, `AccentColor`, `Field`) give the colors. `Theme` comes from
  them, and drawn widgets use it. A change of `prefers-color-scheme` at run
  time reads the theme again, resets the measure cache and draws everything
  again.
- **Frames.** `setFrame` sets `left`, `top`, `width` and `height` in CSS
  pixels, in the host or in the content `<div>` of the container.
- **Measure.** The size is the natural size of a probe element of the same
  kind, with the same CSS, in a hidden container in the host. The answer is
  cached for the props, the width limit and the theme. A label is measured
  at its width limit, so it wraps where the browser wraps it.
- **Controlled values.** The page writes a value only when it differs from
  what the element shows, and never while it composes. The page reports a
  text only when it differs from the last one it reported. A text field
  reports `input` events. A number field and a slider report `input`.
  Checkboxes, radios and `<select>` report `change`.
- **Composition.** `compositionstart` and `compositionend` set `composing`.
  `input` events with `isComposing` are not reported. At `compositionend`,
  the page reports the text once, then `composition_end`. A Return that ends
  a composition (Safari sends it after `compositionend`, and other browsers
  send `keyCode` 229) is not a submit.
- **Focus.** The focus chain of the runtime (native elements and drawn
  focusable elements) drives `focus()`. A focused control reports `focus`
  and `blur` to the runtime. Tab and Shift-Tab in a control move along the
  chain. At the last stop, Tab goes on to the page around the app. At the
  first stop, Shift-Tab does the same (`fabrum_focus_wraps` says so; a modal
  scope never lets the keyboard out). Every enabled interactive control is in
  the chain (the theme says `full_keyboard_access`).
- **Stacking.** The scene lists canvas layers and controls in paint order.
  The page puts them in their parent in that order, with a matching
  `z-index`, and moves only the nodes that are out of place (moving a node
  takes its focus). Every canvas layer of the scene is drawn, each with its
  own damage.
- **Pointer routing.** Canvas layers have `pointer-events: none`. The page
  listens in the capture phase. If drawn content is over the control at the
  point (a layer above it, with something drawn there), the module gets the
  whole gesture, and the control does not see the press, its focus or its
  click. Otherwise the control gets the pointer. The empty space of the host
  and of a scroll view is the module's. A wheel over a control that scrolls
  stays with the control.
- **Scroll views.** `setContentSize` sizes the content `<div>`. The scroll
  event reports the offset (`Event.scroll`). `scrollTo` sets `scrollLeft` and
  `scrollTop`. The canvas layers of a container are as large as its content,
  which can be longer than a canvas can be, so each is a `<div>` with canvas
  tiles of at most 2048 px, made near the visible part and a screen around it.
  A new tile makes the module draw every layer whole once.
- **Not done.** Tab from a drawn element still wraps around, so a page
  with no control in the chain cannot leave the app by Tab (FW-014 sets the
  policy). The first measure runs before web fonts load.

### Text on the web

On the web, rich text is DOM text. `ui.richText`, and `ui.text` and `ui.print`
inside a selection scope (`selectable = true`), become `Spec.rich_text`
elements. The browser lays them out and draws them. The backend says so with
`Backend.VTable.dom_text`. On other platforms fabrum draws this text.
`controls: false` also draws it, because it makes no DOM controls.

This gives the browser's selection, its touch selection handles, copy, find
in page and screen reader access. Text inside drawn widgets stays on the
canvas: that is text in an element that takes clicks, drags or focus, and
text with `overflow` other than `.visible`.

- **Element.** A paragraph is a `<div>` with the base style (family, size,
  weight, line height, color, alignment, wrap) as inline CSS. Each run is a
  `<span>` with the styles that it changes (weight, italic, family or the
  monospace stack, size, color, background, underline, strike). A run with a
  link is an `<a role=link tabindex=0>`. Text goes in as text nodes, never as
  markup. The link style of `RichTextOptions.link_style` is applied in the
  module, so a link run carries its final look.
- **Updates.** A changed paragraph keeps its element. Its nodes stay when
  their look is the same, and only their text changes. A selection inside a
  message that streams (grows at the end) stays.
- **Links.** A click or Return on a link sends `Event.link` (kind 9 of
  `fabrum_native_event`), and the module calls `on_link` with the link ID.
  A link needs a keyed paragraph, as on other platforms. Tab in a paragraph
  goes on in the page: links are tab stops of the browser, not of the
  fabrum chain.
- **Measure.** The browser measures a probe with the same CSS. The size is
  cached for the content, the width limit and the theme (4,096 entries), so a
  frame reads from the browser only for a paragraph that is new or has a new
  width. A cached frame forces no layout. The first measure of many new
  paragraphs (the first frame of a long page) forces one layout for each, in a
  small hidden subtree. A paragraph is measured at its final width, so the
  text does not clip. Web fonts that load late are not measured again.
- **Selection.** A paragraph in a scope has `user-select: text`. Other
  paragraphs have `pointer-events: none`, so a press goes through to what is
  below, and the text is not selectable. Only the links take the pointer. The
  press on a selectable paragraph goes to the browser, not to the module, so
  the module sees no pointer events there. Touch works through the same
  route: the page does not call `preventDefault`, does not capture the
  pointer and does not start its long press timer on DOM text. A swipe on a
  list still scrolls it.
- **Copy.** The page handles `copy` when the selection touches fabrum
  paragraphs. It walks the paragraphs in document order, takes the part of
  each in the selection, and joins them with a newline. A paragraph that is
  selected whole gives its `copy_text`, if it has one. The result is plain
  text. A selection in a text field is left to the browser.
- **Virtual list.** Rows outside the view are not in the DOM. The browser keeps
  a selection by DOM nodes, so a selection that spans more rows than the DOM
  has loses the middle when the list scrolls. This is the browser's limit. Fabrum does not
  keep selected rows mounted, because that could be a very large range. The
  list's `copy_text` function is not used on the web. Find in page (Cmd+F)
  also sees only the mounted rows, which are the rows near the view.
- **Order.** Elements are in the DOM in the order of the scene, which is the
  order of declaration. Selection and the reading order of a screen reader
  follow it. Drawn content that moves a canvas layer between paragraphs
  does not change the order of the paragraphs.
- **Pointer routing.** The rules of "DOM controls" apply. Drawn content over
  a paragraph takes the press. Drawn content under it does not.
- **`Runtime.selectedText`** and `selectAllText` do not see the browser's
  selection. They return nothing on the web.
- **Not done.** Links are not in the focus chain of fabrum (the browser
  moves focus between them). The paragraph is not measured again when a web
  font loads. A paragraph in a drawn clickable element stays drawn, and
  has no browser selection. Touch selection handles were checked only in
  emulation (Chromium with a touch profile). A check on Android Chrome and
  iOS Safari is still open (see the work item FW-012).

### Page layout

```
<div id="app">          the host element: positioned, takes input, background = theme
  <canvas layer 0>      drawn content; z-index = its slot in the scene
  <input>, <button> ... DOM controls, in the order of the scene
  <canvas layer 1>      a second layer, when drawn content must cover a DOM control
  <div scroll view>     a native container
    <div content>       its content, with its own controls and layers (tiles)
  <div probes>          hidden: probes for measure and the theme
  <textarea mirror>     hidden: the text input of a focused drawn text editor
  <div safe area>       hidden: reads env(safe-area-inset-*)
</div>
```

Canvas layers are transparent. The host element has the color of
`Theme.window_background`, which the page sets from the system's `Canvas` color.

### The module boundary

All arguments are numbers. Strings go through the module memory. The memory
can grow in any call, so the script keeps no view of it across calls.

Imports, in the `fabrum` namespace:

| Import | Signature | What it does |
|---|---|---|
| `now` | `() -> f64` | `performance.now()`, the time base of `requestAnimationFrame` |
| `random` | `(ptr, len)` | fills bytes with `crypto.getRandomValues` |
| `log` | `(level, ptr, len)` | writes a line to `console` (0 error, 1 warn, 2 info, 3 debug) |
| `request_frame` | `()` | asks for a frame; the script schedules it after the current call |
| `set_cursor` | `(kind)` | 0 default, 1 pointer, 2 text |
| `set_background` | `(rgba)` | the color behind the canvas layers |
| `measure_text` | `(text_ptr, text_len, font_ptr, font_len, letter_spacing, out_ptr)` | `measureText` on an offscreen context; writes two `f32` (width, height) |
| `draw` | `(layer, ptr, len, offset_x, offset_y)` | draws a command buffer into a layer, moved by minus the offset |
| `native_create` | `(id_lo, id_hi, spec_ptr, spec_len, value_ptr, value_len, parent) -> handle` | makes a control; 0 is failure |
| `native_update` | `(handle, spec_ptr, spec_len)` | the props of a control |
| `native_destroy` | `(handle)` | removes a control |
| `native_set_frame` | `(handle, x, y, w, h)` | CSS pixels, in the parent |
| `native_set_content_size` | `(handle, w, h)` | the content of a scroll view |
| `native_scroll_to` | `(handle, x, y)` | sets the offset of a scroll view |
| `native_measure` | `(handle, max_w, max_h, out_ptr)` | writes two `f32`; a negative limit is none |
| `native_set_value` | `(handle, ptr, len)` | a value record |
| `native_composing`, `native_can_focus` | `(handle) -> u32` | |
| `native_focus` | `(kind, handle)` | 0 a control, 1 the canvas, 2 none |
| `native_present` | `(ptr, len) -> u32` | stacks controls and layers; 1 if a layer was cleared |
| `native_theme` | `(out_ptr)` | ten `u32`: seven colors, font size and control height as `f32`, flags |
| `service` | `(kind, id, ptr, len) -> u32` | starts a service request (see "Services on the web"); 0 if the page can not do it |
| `location_get` | `(ptr, cap) -> u32` | writes the page URL relative to the base; returns the length it needs |
| `location_set` | `(mode, ptr, len) -> u32` | pushes (0) or replaces (1) the history entry; 1 if the URL is outside the base |
| `task_start` | `(id_lo, id_hi, name_ptr, name_len, arg_ptr, arg_len) -> u32` | starts an async import (see "Async imports on the web"); 0 if the page can not run imports |
| `task_cancel` | `(id_lo, id_hi)` | drops an async import; the page posts no answer for it |

Exports:

| Export | Signature | What it does |
|---|---|---|
| `fabrum_start` | `(width, height, flags) -> u32` | makes the runtime; 0 is success. Flags: coarse pointer (1), reduced motion (2), dark (4), Apple (8), DOM controls (16), inline text (32), accessibility mirror (64) |
| `fabrum_resize` | `(width, height)` | a new viewport size, in CSS pixels |
| `fabrum_invalidate` | `()` | draws everything in the next frame |
| `fabrum_next_frame` | `() -> f64` | negative: idle. Zero: due now. Else the time it is due |
| `fabrum_frame` | `(now_ms) -> u32` | runs a frame and draws; 1 if it drew |
| `fabrum_frame_count` | `() -> u32` | frames run, for tests |
| `fabrum_pointer` | `(x, y, buttons, modifiers, long_press) -> u32` | a pointer event; 1 if the app took it |
| `fabrum_pointer_cancel` | `()` | the page lost the pointer |
| `fabrum_wheel` | `(x, y, dx, dy, buttons, modifiers) -> u32` | a scroll by CSS pixels |
| `fabrum_key` | `(phase, modifiers, key_len, code_len) -> u32` | a key; the names are in the scratch space |
| `fabrum_text` | `(ptr, len) -> u32` | text committed without keys |
| `fabrum_text_client` | `(ptr, cap) -> u32` | the record of the focused drawn text editor (see "Text entry on touch devices"); 0 for none |
| `fabrum_text_edit` | `(kind, a, b, ptr, len) -> u32` | what the user did to the hidden text input: commit, pre-edit, replace, select, command |
| `fabrum_safe_area` | `(top, right, bottom, left)` | the insets of the window, in CSS pixels (`ui.safeArea()`) |
| `fabrum_focus_move` | `(forward)` | moves focus along the chain |
| `fabrum_native_event` | `(id_lo, id_hi, kind, a, b, ptr, len) -> u32` | what the user did to a control (see `Controls` `EVENTS`; kind 9 is a link of rich text) |
| `fabrum_layer_hits` | `(layer, x, y) -> u32` | whether drawn content of the layer is at the point |
| `fabrum_focus_wraps` | `(forward) -> u32` | whether Tab (or Shift-Tab) would wrap around the chain |
| `fabrum_reply_index` | `(id, index)` | answers a request with an index; negative is none |
| `fabrum_reply_text` | `(id, ptr, len, has)` | answers a request with text, or none |
| `fabrum_reply_file` | `(id, name_ptr, name_len, bytes_ptr, bytes_len, has)` | answers a file chooser |
| `fabrum_popstate` | `(ptr, len)` | the user moved in the history; the text is the new relative URL |
| `fabrum_should_close` | `() -> u32` | the page is about to unload; 0 if a close guard of the app holds it |
| `fabrum_scratch` | `() -> ptr` | 256 bytes for short strings |
| `fabrum_alloc`, `fabrum_free` | `(len)`, `(ptr, len)` | memory for longer strings. `free` needs the same length as `alloc` (use 1 for an empty string) |
| `fabrum_task_done` | `(id_lo, id_hi, status, ptr, len)` | answers an async import: status 0 is a result, else a failure message |
| `fabrum_post` | `(handle, ptr, len) -> u32` | posts bytes to a handler of `interop.onPost`; 0 if the number is not live |

The `Fabrum` class in the script takes an `env` object (clock, canvas
layers, timers) so a test can run a module without a DOM. `zig build
test-web-node` does this with a fake page (see Tests).

### What differs from other platforms

- One thread. `Runtime.poster()` works from the thread that runs frames.
  Posts from another thread are not possible.
- Tasks (`Update.run`, `Ui.task`) do not run: the runtime's `std.Io` has no
  concurrency, so a task cannot start and `run` returns an error
  (`error.ConcurrencyUnavailable`). Use async imports instead: the page
  runs a promise for the app (see "Async imports on the web").
- The runtime gets its `std.Io` from `app.platform.web.io`: a clock from
  `performance.now()`, random bytes from `crypto.getRandomValues`, and
  nothing else (it copies `std.Io.failing`). It does not use `std.Io.Threaded`,
  which does not build for freestanding. A mutex that is not contended
  works; the message queue uses one.
- Logs go to `console` through `std_options.logFn`. The program's root file
  must set `std_options` and `panic`, as in the example above.
- The services are the page's own (see "Services on the web"). A page has
  no menu bar, so declared menu items (`app.menus.item`) do nothing. A
  declared alert (`app.dialogs.alert`) is a `<dialog>`.
- Text is measured by the browser, so the layout depends on the fonts of the
  device. `Style.font_family == null` is `system-ui`. A family name is quoted,
  and `sans-serif` follows it as the fallback.

### Accessibility

The page keeps a DOM mirror of the accessibility tree of drawn content
(`web/a11y.js`, see hybrid-design §23). `start` makes it unless
`options.accessibility` is `false`. It needs the `fabrum_start` flag
`accessibility` (64), which the script sets when it has a mirror.

- The module calls the import `a11y_update(ptr, len)` after a frame that
  changed the tree. The record is the accessibility batch of `web/wire.zig`.
- The mirror is a `<div data-fabrum-a11y>` in the host, with the same
  nesting as the tree. Its elements are transparent, take no pointer events,
  and sit at the frames of the nodes. They have ARIA roles, labels and
  states: `list` and `listitem` (with `aria-setsize` and `aria-posinset`, and
  `aria-rowcount` on the list), `button`, `link`, `checkbox`, `switch`,
  `radio`, `slider`, `progressbar`, `textbox`, `spinbutton`, `heading` with
  `aria-level`, `dialog`, `menu` and `menuitem`.
- A focusable node has an element with `tabindex="-1"`. The mirror gives it
  DOM focus when drawn focus moves. When something focuses a mirror element
  (a screen reader), the mirror asks for the `focus` action.
- A `click` on a mirror element is a `press` action (`fabrum_a11y_action`). A
  real pointer never gets to the element.
- A native placeholder has `aria-owns` to the DOM control.
- Tab and Shift-Tab: the module takes them while drawn focus is not at an end.
  At the end of the Tab order (`Runtime.focusWraps`), the script does not call the
  module. It clears drawn focus (`fabrum_blur`) and focuses the next element of
  the page that Tab reaches (`exitFocus`).
- Text that the page shows as DOM text (rich text, see "Text on the web") has a
  placeholder node with the flag `dom_text`. The mirror makes no element for it,
  because the browser's own text is in the accessibility tree already. The app sets
  nothing. `isDomOwned(id)` (an option of `start`) can name more nodes for tools.
- The mirror takes DOM focus only from the host, its elements or the page body. A
  dialog, a menu or a field of the page keeps its focus. Focus that moves into the
  host does not end a press (the host's `blur` ignores it).
- A grid (`ui.grid`) is a text input to assistive technology, with the `label` option,
  and takes the focus like other drawn elements.

Exports added: `fabrum_a11y_action(id_lo, id_hi, action, argument)`,
`fabrum_a11y_resync()` and `fabrum_blur()`.

`test/web/a11y_test.mjs` (in `zig build test-web-node`) checks the batch
format, the elements, order and removal, actions, focus and Tab on the fake
DOM, with the form example's drawn widgets.

### Async imports on the web

An async import is work that the page does for the app, with a promise. The
app names the work and gives it bytes. The answer comes back as a message,
like a task result on a native platform. The same code runs on every
platform: on the web the page does the work, and elsewhere a task thread
runs the Zig function of the operation. See
[concurrency](guides/concurrency.md#run-the-same-work-on-the-web-and-natively).

An operation is a type with a name:

```zig
const Fetch = struct {
    // The page's function for this name is `tasks.fetch`.
    pub const name = "fetch";
    // Optional: runs on a task thread when there is no page.
    pub fn run(task: *app.Task, arg: []const u8) app.ImportReply {
        _ = task;
        _ = arg;
        return .{ .failed = "no network here" };
    }
};
```

The app starts it with `ctx.runImport(Fetch, url, ctx.handler(.reply))`,
`ctx.runImportKey(key, Fetch, url, handler)` or, from a view,
`ui.taskImport(key, .{}, Fetch, url, handler)`. The handler takes an
`app.ImportReply`: `.ok` with the bytes, or `.failed` with a message. Both
slices are valid until `update` returns. Copy what the app keeps. The key,
the restart value and `ctx.cancel(key)` work as for tasks.

The page gives the function in the options of `start`:

```js
start("./app.wasm", {
  tasks: {
    fetch: async (arg, { signal, name }) => {
      const response = await fetch(new TextDecoder().decode(arg), { signal });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      return await response.text();
    },
  },
});
```

- `arg` is a `Uint8Array`. It is a copy.
- A string, a `Uint8Array`, an `ArrayBuffer` or another typed array is a result.
  `undefined` is an empty result.
- A throw or a rejection is a failure. Its message is the error's message.
  A name without a function is also a failure.
- The function never runs inside a call of the module. The page starts it in a
  microtask. The answer comes from a microtask, too, so the module is never
  called from inside one of its own calls.

**Cancellation.** When the app cancels an import, replaces it by key, or
removes its declaration, the page aborts `signal`. The page posts nothing for
that import, even if the promise goes on and ends with a result. The runtime
does not wait for the promise. A new import with the same key can start
before the old promise ends. This is different from a native task, where the
runtime waits for the old function to return. A function that has side effects
must use `signal` to stop them.

**Shutdown.** `Fabrum.dispose()` aborts every import that is out and stops
all answers.

### Streams on the web

A stream is an async import with many answers: a timer, a server-sent event
stream, a WebSocket. The app starts it once. The page gives many items, then
one end. The same code runs on every platform. See
[concurrency](guides/concurrency.md#stream-many-results-from-one-start).

The operation is a type with a `name`, like an import. The page function for
the name is in `streams` of the `start` options:

```js
start("./app.wasm", {
  streams: {
    ticks: async (arg, { signal, emit, push, drained, onInput, name }) => {
      for (let i = 0; await push(`tick ${i}`); i++) await sleep(1000, signal);
    },
  },
});
```

- `arg` is a `Uint8Array`, a copy. `signal` is an `AbortSignal` that aborts
  when the app cancels the stream.
- `emit(value)` offers one item (a string or bytes). It returns at once with a
  status string:
  - `"accepted"`: the item is queued.
  - `"full"`: the queue is full. The item is **not** queued.
  - `"closed"`: the stream ended or the app canceled it. Stop.
  - `"too_large"`: the item is bigger than the byte budget. It can never fit.
- `drained()` returns a promise. It settles when the queue can have room
  again, or when the stream closes. Try `emit` again after it.
- `push(value)` does that loop. It resolves to `true` when the item is queued
  and to `false` when the stream is closed.
- `onInput(callback)` gets the bytes that the app sends with
  `ctx.streamSend(key, bytes)`. Each call runs in a microtask. Bytes that come
  before the call to `onInput` wait, up to 64 KiB.
- The promise that the function returns ends the stream when it is fulfilled.
  A throw or a rejection fails the stream with the message of the error. A
  name without a function is also a failure.

**Back pressure.** Each stream has a budget (`StreamBudget`): a number of
items and a number of bytes that are queued for `update`. The page can not
block, so a full budget is an answer, not a wait. A source that can pause
(a timer, a fetch reader, an async iterator) keeps the item, awaits
`drained()` and tries again. This is what `push` does. A source that can not
pause (a WebSocket gives its messages when it wants) has two choices. It can
drop the item and count it, then tell the app in a later item. Or it can fail
the stream. The core never drops an item on its own.

**Order and cancel.** Items reach `update` in the order of `emit`. The end
comes after all queued items. Nothing reaches `update` after a cancel or
after the end. Messages that were queued before the cancel are dropped. The
page gets `"closed"` from `emit`, and it aborts `signal`. As with imports,
the runtime does not wait for the promise of the function.

**Calls into the page.** The runtime calls `stream_start`, `stream_send` and
`stream_ready` of the `fabrum` namespace. These only start work or resolve a
promise. The page answers with the exports `fabrum_stream_item` and
`fabrum_stream_end`, from a microtask. The module is never called from inside
one of its own calls.

### The app's own JS

An app can add imports to the same module. Declare them in Zig with the
module name of your choice (not `fabrum`):

```zig
extern "app" fn set_online_handle(handle: u32) void;
```

Give them in the options of `start`. A value is an object of functions, or a
function that gets the `Fabrum` host and returns that object:

```js
start("./app.wasm", {
  imports: {
    app: (fabrum) => ({
      set_online_handle: (handle) => {
        window.addEventListener("online", (e) => fabrum.post(handle, e.type));
        window.addEventListener("offline", (e) => fabrum.post(handle, e.type));
      },
    }),
  },
});
```

`start` fails if `imports` has a `fabrum` key. If the module needs an import
that the page does not give, the browser refuses to load the module and names
the import.

To call into the module, use these helpers of the `Fabrum` host:

- `fabrum.post(handle, data)` posts a string or bytes to a handler. It
  returns false if the number is not live. A frame runs after it.
- `fabrum.withBytes(data, (ptr, len) => ...)` copies bytes into the module
  (with `fabrum_alloc`), calls the function and frees the copy. Use it to pass
  a string to your own export. Never keep `ptr` after the function returns,
  and never keep a view of `memory.buffer` across a call: the memory can grow.
- `fabrum.enter(call)` runs a call into the module and schedules the next
  frame. Use it for each call into the module that comes from a page
  callback. Call it from callbacks of the page (an event, a timer, a promise),
  not from inside an import.

On the Zig side, `app.platform.web.interop.onPost(ctx.poster(), ctx.handler(.pushed))`
stores a `Handler([]const u8)` and returns its number. Give the number to the
page, as in the example above. `interop.offPost(number)` removes it. The
number carries a generation, so a removed number stays dead when its slot is
used again. The message borrows a copy of the bytes until `update` returns.
Call `onPost` from `update`.

The `fetch` example (`examples/fetch_web.zig`, page `examples/web/fetch.html`)
shows both: a fetch of a JSON file with a cancel button and a 404 case, and
an online and offline notice that the page posts.

### Text entry on touch devices

`web/input.js` edits drawn text in place. It is for the drawn text editors
(`app.drawn.textEditor`, and the drawn text fields). DOM text controls
already do this with the browser. On a phone, a drawn editor needs the same
on-screen keyboard, input method, autocorrect and predictive bar. On a
desktop browser, it needs the input method. The mirror is on in every
browser by default, so a drawn editor on the web matches AppKit, GTK and
Win32.

**The mirror.** While a drawn text editor has focus, the page keeps one hidden
`<textarea>` in the host: the mirror. The mirror is at the drawn caret, nearly
transparent (not `display:none`, which would not take the keyboard), with a
16 pixel font (iOS does not zoom the page then) and `aria-hidden`. A tap on
the editor gives it the keyboard in the `pointerup` handler, in the same
gesture, because iOS shows the keyboard only then. The module's frame for the
tap runs first (`Fabrum.flush`), so the editor is known.
A textarea works on every browser that has a touch keyboard. `EditContext`
(Chrome 121 and later) is not used: iOS Safari does not have it, and the
mirror gives autocorrect the real text around the caret.

**The module is the source of truth.** The mirror holds a copy of the editor's
text and selection. The page writes the copy after each frame, only when it
differs. Anything the user does to the mirror is a request, and the next
frame writes back what the editor really has (so an app that refuses an edit
wins). While the browser composes text, the page does not write to the mirror.

**From the mirror to the editor.** The calls are in `Fabrum.textEdit`:

| Browser event | Call |
|---|---|
| `compositionupdate` | `preedit` with the composed text |
| `compositionend` | one `commit` with the final text |
| `input` (typing, Backspace, autocorrect, a replacement, a paste) | the page compares the text before and after, and sends `commit` for text typed at the caret, or `replace` of the changed range |
| selection change (`select`, `selectionchange`) | `select` with anchor and head (a backward selection stays backward) |
| `beforeinput` for a line break, undo or redo | `command` (a single-line editor submits on newline) |

Offsets that cross the boundary are UTF-8 bytes. The mirror's are UTF-16
units, and the page converts them against the exact text of the last write.
The mirror owns printable keys, Backspace and Delete: their `keydown`
does not reach the module, so the browser edits and the page sends the
result. Arrow keys, Enter, Tab, Escape and shortcuts (Control or Command
with a key) go to the module through `Runtime.key`, as on the desktop.
A key event that the module does not take goes on to the textarea.

**When the keyboard goes.** When the editor loses focus (a press elsewhere
that clears focus, or Escape), the page removes the mirror and gives the
focus back to the host. When the user hides the keyboard (the mirror
blurs), the page does not take it back until the next tap.

**Desktop browsers.** The mirror does not change what a physical keyboard and
a mouse do:

- The mirror has `pointer-events:none`, so a click or a drag in the drawn
  editor goes to the module. The press keeps the focus in the mirror.
- Arrow keys, Home, End, Enter, Escape and shortcuts (Control or Command with
  a key, such as select all, copy, paste and undo) go to the module. The
  module then writes the new selection to the mirror.
- Tab and Shift-Tab move the drawn focus. When the chain would wrap (the last
  element for Tab, the first for Shift-Tab), the keyboard goes on to the
  page, as it does for a DOM control. Without the mirror, a drawn element
  keeps Tab in the host.
- When the focus leaves the mirror for the page, the mirror does not take it
  back until the next click on a drawn editor.

**No inline path.** Without the exports (an older module) or with
`start(..., { inlineText: false })`, the page does not make the mirror. A
touch device then uses the modal text request (`Update.systemText`), and a
desktop browser gets the characters of `keydown` only, without an input
method. `Capabilities.inline_text` tells the app.

**Secure fields.** A `<textarea>` cannot hide its text, and the keyboard may
offer predictions for it. For a drawn secure field the page sets
`autocorrect`, `autocapitalize` and `spellcheck` off. The mirror's text is
transparent and not exposed to assistive technology. A page that needs more
(a one-time code, a password manager) should use a DOM `secure_field`.

**Module boundary.** `fabrum_text_client(ptr, cap) -> u32` writes the record
of the focused drawn editor and returns its length (0 for none; when `cap` is
too small it writes nothing and returns the length that it needs). The record
is little endian: `version` (1), `flags` (1 single line, 2 secure, 4
pre-edit showing), the element ID as two `u32`, the caret `x`, `y`, `width`,
`height` as `f32` in CSS pixels from the top left of the viewport, the
`anchor`, `head` and `length` as `u32` (UTF-8 bytes), then the text.
`fabrum_text_edit(kind, a, b, ptr, len) -> u32` applies an edit: kind 0
commit (the text), 1 pre-edit (the text, cursor `a`..`b` or `0xffffffff`), 2
replace (bytes `a`..`b` of the editor's text become the text), 3 select
(anchor `a`, head `b`), 4 command (`a` is 0 newline, 1 line break, 2 undo, 3
redo). It returns 1 when an editor took it. The editor clamps offsets to
its text.

### Safe area and the on-screen keyboard

`ui.safeArea()` gives the insets of the window that something else covers,
in points (`layout.Padding`: `left`, `right`, `top`, `bottom`). They are zero
on the desktop. On the web the page reads `env(safe-area-inset-*)` through a
hidden probe element, at start and on each `resize` and `orientationchange`,
and calls `fabrum_safe_area(top, right, bottom, left)`. Views run again when
the insets change. The page must have `viewport-fit=cover`, as the examples
have. A page can add to the insets with the CSS custom properties
`--fabrum-safe-top`, `--fabrum-safe-right`, `--fabrum-safe-bottom` and
`--fabrum-safe-left` (the larger value wins). This serves tests and pages that
have their own bars. The insets are not applied by fabrum: a view pads its
content by them, as `examples/phone_web.zig` does.

The page follows `visualViewport` (`resize` and `scroll`). When the keyboard
covers more than 80 points of the layout viewport, the host element gets the
height of the visible part, so the runtime lays out in the part that the
keyboard leaves. This is for a host that fills the window down to its bottom
edge and is positioned (`position: fixed` with `inset: 0`, as the examples
have). A host inside a page keeps its size: the page can follow
`visualViewport` itself. On iOS, where the visual viewport pans over the
page, the host also moves by `offsetTop`. Pinch zoom is not a keyboard: the
page ignores the visual viewport while its scale is not 1. The bottom inset
is zero while the keyboard shows, because the keyboard covers the home
indicator. The host's own `height` and `transform` styles come back when the
keyboard goes.

The page makes the viewport smaller, and does not report an inset, for these
reasons:

- A layout that has the visible size needs no new API in views. Fixed bars
  and scroll views just work.
- The runtime already scrolls scroll views to keep a caret visible. After a
  smaller viewport, `Runtime.revealFocus` asks the next frame to scroll the
  focused element into view (`Core.scrollIntoView`), after the layout.
- Chrome on Android resizes the layout viewport itself with
  `interactive-widget=resizes-content` in the viewport meta (the `phone`
  example has it). Then the visual viewport equals the layout viewport,
  nothing is taken off twice, and the host's own size does the work.

Not done: selection handles for drawn editors. A long press selects the
word (as a double click does). Dragging the handles is a follow-up.

### Services on the web

`app.platform.web.services.Host` implements `app.platform.Services`, and
`exportApp` installs it. A request goes to `services.js` as one `service`
import call. It has a kind, a request number and a JSON text. The script
shows the user interface and later calls `fabrum_reply_*` with the same
number. If the page can not show it (an error), the answer is a cancel. The module keeps the replies that wait in a table, so a late or
repeated answer does nothing. The script runs each request in a microtask,
after the module's call returns. It is still in the same task as the click
or key of the user, so the browser allows a file chooser or a clipboard write.

| Service | What the page does |
|---|---|
| `message` | A modal `<dialog>` with an OK button. It honors `timeout_ms`. |
| `confirm` | A modal `<dialog>` with the buttons. The default button has focus, so Enter presses it. Escape answers null. |
| `menu` | A popover (`popover="manual"` when the browser has it) at `at`, kept inside the window. Arrow keys, Home and End move. Enter and Space choose. Escape closes (or goes up one submenu level). A press outside closes it. Disabled items are skipped. |
| `editText` | A modal `<dialog>` with an `<input>` (or a `<textarea>` for `multiline`). The flags set the input type. Enter answers. `max_len` limits bytes. |
| `openFile` | An `<input type=file>` with `accept` from `extensions`. The reply is the file name, not a path. |
| `openFileData` | The same chooser. The reply has the name and all bytes. |
| `openDirectory` | Not provided: `error.Unsupported`. |
| `writeClipboard` | `navigator.clipboard.writeText`. If it fails, a hidden `<textarea>` and `execCommand("copy")`. The script also keeps the text. |
| `readClipboard` | `navigator.clipboard.readText`. If the browser refuses, the reply is the text that this page copied last, or null. |
| `quit` | Nothing. A page does not quit. |
| `close`, `cancelClose` | `close` calls `window.close()` (it works only for a window that a script opened) and stops the unload guard from asking again. `cancelClose` makes the guard ask again. The guard works again 0.5 second after `close`, when the browser did not close the window. |

Browsers allow the clipboard and the file chooser only after a user action.
The services run in the handler of the click or key that started them, so a
button or a copy key works. A request that starts later (a timer) can fail.
Firefox and Safari ask the user before a script reads text that the page did
not copy. In that case `readClipboard` waits for the answer of the user.
Chromium refuses without a permission, and the reply is the page's own copy.

**Close guard.** The script listens for `beforeunload` and calls
`fabrum_should_close`, which is `Runtime.shouldClose(.window)`. If the app
declared `ui.guardClose`, the guard message runs, and the script calls
`preventDefault` so the browser asks its own generic question. A page can
not wait for an app dialog while it unloads. A guard handler can show its
own confirm dialog for the user who stays. It calls `ctx.close()` when the
user agrees, and `ctx.cancelClose()` otherwise.

**Declared alerts.** `app.dialogs.alert` is a `<dialog>`, as `confirm`. A
button answers with a `response` event. Escape answers with a button that is
named "Cancel", if there is one. Without one the alert stays.

### The page URL

`app.platform.web.services` has the page URL and history for apps that want
a link for each screen. All URLs are relative to a base, so the app does not
know the path prefix. The base is the directory of the page when it starts.
The `base` option of `start` changes it.

```zig
const web = fabrum.app.platform.web;

// in update
var buffer: [web.services.max_url]u8 = undefined;
const now = try web.services.location(&buffer); // "", "?page=2", "items/3#top"
try web.services.push("items/3");               // a new history entry
try web.services.replace("?page=2");            // changes the current entry
web.services.onPopState(ctx.poster(), ctx.handler(.moved)); // Handler(?[]const u8)
```

- `location` returns `path?query#fragment` without a leading slash. It is
  empty at the base. It is empty too when the page is outside the base.
- `push` and `replace` resolve the URL against the base. A URL on another
  origin, or outside the base path, gives `error.OutsideBase`. A `..` that
  leaves the base is outside it. They do not reload the page. They send no
  `onPopState` message, because the app made the change.
- `onPopState` takes a message for each move in the history (the Back and
  Forward buttons). The text is the new relative URL. The message borrows it
  until `update` has run. There is one subscription: a new call replaces the
  old one. Call it once, for example at the first message.
- A reload or a link to a pushed URL asks the server for that URL. A static
  server has no file there. Use query strings or fragments (`?page=2`,
  `#top`) with a static server, or use a server that answers with the app's
  `index.html` and set `<base href>` in the page.

### PWA template

`zig build web` makes each example an installable app that works offline.
Each example folder has these files, made from the templates in
`src/app/platform/web/pwa/`:

    manifest.webmanifest   name, relative start_url and scope, icons, display
    sw.js                  the service worker (versioned)
    pwa.js                 registerServiceWorker(), called by the page
    icon-192.png, icon-512.png

- All URLs are relative to the page or to the worker's scope, so the app
  works under any path prefix. The page has `<link rel="manifest">`, an
  icon and `registerServiceWorker()` (see `examples/web/counter.html`).
- The tool `build/web_pack.zig` fills in the templates. It writes the title
  into the manifest. It puts the list of the app's files and a version into
  `sw.js`. The version is a hash of the names and contents of those files, so
  every new build has a new version.
- The worker caches the files with `cache: "reload"` when it installs. It
  serves them from the cache first, and ignores the query string, so a
  pushed page URL (`?page=2`) loads the app. Anything that is not cached
  goes to the network. Offline, it fails. A page at another path than the
  cached ones could not run anyway: the files of the app have relative
  URLs. Keep the routes of the app in the query string or the fragment.
- A new version installs a new cache, takes control at once
  (`skipWaiting` and `clients.claim`) and deletes the old caches of its own
  scope. The cache names are `fabrum:<scope path>:<version>`, so two apps on
  one origin do not touch each other. A page that is open keeps what it
  loaded, and the next load uses the new files. The app loads all of its
  files at the start, so a page does not mix two versions.
- To make your own app a PWA, copy the example page, add the files that
  the page loads to the `shared` list and the `web_pack` arguments in
  `build.zig`, and give the manifest your name, colors and icons.
- Service workers need a secure context. `https://` and `http://localhost`
  count. Chrome offers to install an app that has a manifest with a start
  URL, a name, a 192 and a 512 pixel icon, a `display` of `standalone`, and
  a worker with a fetch handler.

### GitHub Pages

`.github/workflows/pages.yml` builds `zig build web -Doptimize=ReleaseSmall`
on each push to `trunk` and deploys `zig-out/web/` with the Pages actions.
The site is at `https://<owner>.github.io/<repository>/`, which is a path
prefix. `zig-out/web/index.html` links to each example. A repository owner
must set Pages to "GitHub Actions" in the repository settings once.

### Manual checklist: Android Chrome and iOS Safari

Run this before a release, on a real phone. Serve the site over `https://`
(GitHub Pages, or a tunnel to a local server). The automated tests do not
check any of this.

1. Open the Services example, and the Counter.
2. Install:
   - Android Chrome: the menu has "Install app". The icon comes on the home
     screen. It opens without the address bar (standalone).
   - iOS Safari: Share, "Add to Home Screen". The icon is the 192 pixel PNG.
     It opens without the address bar.
3. Offline: open the installed app once, turn on airplane mode, close the app
   and open it again. It must load and run. Check the Counter and Services.
4. Touch: taps press buttons. A long press works. A drag scrolls the long
   list. The page does not zoom on a double tap.
5. Keyboard: tap a text field (the Form example). The on-screen keyboard
   opens, the field stays visible, and typing works. Close the keyboard, and
   the layout comes back.
   - Drawn text editors: open the Phone example (installed, and in the
     browser tab). Do each of these on iOS Safari and on Android Chrome:
     - Tap the message field at the bottom. The keyboard opens in the same
       tap. The field is above the keyboard, and the page does not zoom.
     - Type with the default keyboard. Autocorrect and the predictive bar
       work: accept a suggestion, and the text of the field changes.
     - Type with an input method (Japanese or Chinese pinyin on iOS, Gboard
       glide or voice typing on Android). The composition shows in the
       field and one commit follows. Backspace on the committed text works.
     - Press Backspace until the field is empty, and press Return: the
       text goes to the log, and the keyboard stays.
     - Tap the notes field above. The keyboard stays, and the caret moves
       there. Return makes a new line.
     - Tap in the middle of the text: the caret moves there. A long press
       selects a word.
     - Hide the keyboard (the button of the keyboard, or Back on Android).
       It does not come back until you tap the field again.
     - With the keyboard open, rotate the phone. The field stays visible.
     - Record the device, the OS version, the keyboard and what you saw.
6. Services: Copy then Paste. Message, Confirm and Menu. Open file (the
   chooser offers the files of the device). The Back button of the browser
   after "Push URL" moves in the history.
7. Safe area: the pages use `viewport-fit=cover`. In the Phone example, check
   that no text or field is under the notch, the home bar or the rounded
   corners, in portrait and in both landscape directions. The Fetch, Form,
   Services, Long list and Transcript examples pad their content by
   `ui.safeArea()` too: check them the same way. Counter and Grid fill the
   window with a shared component and do not pad.
8. Update: deploy a new build, open the app, close it and open it again.
   The new build runs.

### Tests

`zig build test` compiles the web examples and runs the encoder and key
tests on the host. `zig build test-web-node` needs `node` (version 20 or
later, no packages). It loads the counter module with a fake page and checks:

- the first frame draws the whole layer, and the next ones draw damage only
- the command buffer: header, commands, balanced clips
- an idle page runs no frame and has no timer or animation frame scheduled
- a frame in the future uses one timer and no animation frame
- clicks, keys, resize and a change of pixel ratio
- memory growth between calls

The second (`test/web/controls_test.mjs`) loads the form example with the
real `controls.js` on a fake DOM (`test/web/fake_dom.mjs`: elements, events
with bubbling, focus, no layout). It checks the props of every kind, frames
and stacking, that a frame that changes nothing moves no node, controlled
values, composition, focus order, scroll events, a drawn layer over controls,
measure and its cache, and theme changes.

The third (`test/web/text_test.mjs`) loads the transcript example on the same
fake DOM and checks rich text: the paragraph and its runs, links that call the
module, a paragraph that grows and keeps its nodes, the order of the
elements, the measure cache and the text of a copy.

The fourth (`test/web/tasks_test.mjs`) loads the fetch example with a fake
`tasks.fetch` that the test settles by hand. It checks async imports (a
result as a string or as bytes, a rejection, a throw, a missing function and a
result of a wrong type), cancel and replacement (the signal aborts and a late
answer posts nothing), the app's own import, `fabrum.post` with a live and a
dead number, the reserved `fabrum` module name, and `dispose`.

`zig build test-web-text` runs `test/web/text_browser_test.mjs` in Chromium,
Firefox and WebKit with Playwright (installed with the other browser tests, see "Browser tests" below). It checks the styles of the runs, a link click, a mouse
selection across paragraphs and rows, copy (with the Markdown of a whole
message), the selection staying while a message streams, find in page, the
rows that leave the DOM, and a touch press and swipe in Chromium with a
touch profile. The long press selection handles need a device.

Real browsers were checked by hand with Playwright (Chromium, Firefox and
WebKit, from a path prefix): typing, a simulated composition (and a real one
through the DevTools protocol in Chromium), Tab order, the slider and the
model, a drawn dialog over the controls, the wheel in a scroll view, a color
scheme change and the long list. A real input method (macOS Japanese in
Chrome and Safari) is not checked yet.

`test/web/input_test.mjs` (in `zig build test-web-node`) tests `web/input.js`
on the fake DOM: the conversions between UTF-16 and UTF-8, the change that
an `input` event made, the keys that the mirror owns, typing, Backspace,
autocorrect, a composition that ends before or after its last `input` event,
a composition that the user cancels, both directions of the selection, a
keyboard that the user hid, the safe area and the visual viewport.

`zig build test-web-desktop` runs `test/web/desktop_text_test.mjs` on a desktop
profile in Chromium, Firefox and WebKit, with a mouse and a keyboard. It
opens the Phone example and checks typed text, arrow keys, Home, End and
Shift selections, select all and undo, a click and a drag in the drawn
editor, a composition (made of events, and by `Input.imeSetComposition` in
Chromium), Enter, Tab and Shift-Tab at the ends of the chain, a click
elsewhere in the page, Escape, copy and paste (Chromium only: the other
engines do not give the page the clipboard in a test), and `inlineText:
false`.

`zig build test-web-touch` runs `test/web/touch_test.mjs` with touch
profiles: Chromium with the Pixel 7 profile, WebKit with the iPhone 15
profile (Firefox has no touch emulation). It opens the Phone example,
taps a drawn editor, and checks that the mirror takes the focus and stays
at the field, that typing, Backspace and Enter reach the editor, that a
composition (made of events in both engines, and by the DevTools protocol
`Input.imeSetComposition` in Chromium) commits once, that the selection goes
both ways with autocorrect, that another editor takes the mirror and Escape
removes it, that the safe area (`--fabrum-safe-*`) reaches the view, and that a
`visualViewport` resize lays the app out in the visible part. The tests
replace `window.visualViewport` with an object that they control. An
emulated browser shows no on-screen keyboard, so these tests prove the page
side. The manual checklist covers a real keyboard. `test-web` runs them too.

**Browser tests.** `zig build test-web` runs `test/web/web_test.mjs` in
Chromium, Firefox and WebKit with Playwright. It needs `node` and `npm`. The
first run installs Playwright (the version in `test/web/package.json` and
its lock file) and the three browsers into `.tools/web-test/`, which git
ignores. Nothing goes into a global place. `zig build test-web-setup` does
only the install, and `node test/web/setup.mjs --with-deps` also installs the
system libraries on Linux. `FABRUM_WEB_ENGINES=chromium,webkit zig build
test-web` runs some engines only. `test-web` also runs the DOM text tests
(`test/web/text_browser_test.mjs`, also `zig build test-web-text`).

The test serves `zig-out/web` with a small Node server on a free port,
under the path prefix `/a/b/`, so each test also checks the prefix. The
drawn apps give no text to read, so the Services example logs a line that
starts with `svc ` for each answer, and the tests read the console. The
tests check:

- the counter, form and long list examples load under the prefix, and their
  DOM controls take clicks, typing and a wheel
- drawn input: a click, Tab and Space, typing into a drawn field and the copy
  and paste keys
- the clipboard (Chromium with permissions: the real system clipboard)
- message, confirm, declared alert, text entry: buttons, Enter, Escape and focus
- a popup menu: arrow keys, a disabled item, a submenu, Escape, a click outside
- the file chooser (`setFiles` with bytes, an empty file and a cancel)
- history: push, Back and Forward under the prefix
- the unload guard
- the manifest, the icons and the worker are served with the right types
- offline: the worker caches the files, the server goes away, the app
  reloads, a page with a query string loads, and a new worker deletes the
  old cache of its scope only
- Chromium only: `Page.getInstallabilityErrors` is empty

Limits of the engines in a headless run: Firefox and WebKit refuse a
script's clipboard read that needs a prompt, so the test checks the paste
through the page's own copy. Firefox of Playwright sends `cancel` before
`change` for a chosen file, so the page waits one second after a `cancel`.
The installed Google Chrome was checked by hand with a real profile: no
installability errors, and the `beforeinstallprompt` event fired, so Chrome
offers to install the app. A private window (the contexts of Playwright with
Google Chrome) reports only `in-incognito`.

Differences of the Linux engines. WebKit 27 on Linux logs a console error for
the viewport key `interactive-widget`, which it does not know. The touch and
desktop text tests ignore this one message and no other. In a selection that
loses its end nodes (a virtual list scrolls them out), WebKit on Linux moves
the ends of the range to rows that stay, so the selection can grow. The
long list sticks to the bottom, so the wheel test scrolls up from the end.
The tests also run on Linux in the container (see
[development](development.md#run-the-web-tests-on-linux)).

## Writing an external platform package

An external platform (an e-reader's toolkit, a game engine's UI layer) is a
`none` host packaged as a Zig module that apps depend on, with its own
`Services` and, if the toolkit has native widgets, an `app.native.Backend`
in `Options.native`. fabrum-platform-inkview is the model:

- The package's module imports `fabrum` and its renderer but **does not
  depend on fabrum** except lazily, for its own tests. The app gives it the
  fabrum it uses, built with `.platform = .none`, so there is one fabrum in
  the program:

```zig
const inkview = b.dependency("fabrum_platform_inkview", .{ .target = target, .optimize = optimize });
const platform = inkview.module("fabrum-platform-inkview");
@import("fabrum_platform_inkview").addFabrum(platform, fabrum_mod);
exe.root_module.addImport("fabrum-platform-inkview", platform);
```

  where `addFabrum` is the package's `pub fn` that calls
  `platform.addImport("fabrum", fabrum)` on its module and on the renderer
  module inside it.

- It exposes `run(Root, gpa, io, props, options)`, which makes the runtime
  with the device's `Capabilities` (InkView: touch, no hover, no animation,
  `gray16`, an on-screen keyboard), the theme, the keymap and its services,
  and hands the toolkit a handler.
- Its host (`src/host.zig` there) maps the toolkit's events to
  `Runtime.mouse`, `key`, `cancelPointer` and `textInput`; runs frames
  after every event while `nextFrame` says one is due, arming a toolkit
  timer for a later one; draws the damage into the framebuffer with the
  renderer; and turns `Runtime.refresh` into the panel's updates (InkView:
  `page` is a full update, `content` a partial one per region,
  `interactive` a fast gray or A2 update with hysteresis and a cleaning
  full refresh afterwards).
- Posts from other threads go through `app.Platform.requestFrame`, which
  sends the toolkit an event to wake its loop.
- Its services wrap the toolkit's modal UI (InkView's `Dialog3`,
  `OpenMenu`, `OpenKeyboard`) and answer through `Reply` and `IndexReply`;
  frames are held while one is up and everything is redrawn when it closes.
- A fake toolkit (`src/fake.zig`) lets the host be tested without the
  device, and the app's components are tested with `app.testing.Harness` as
  on any platform.

## The native contract

Toolkit platforms, and external packages with native widgets, implement
`app.native.Backend`: `create`, `update`, `destroy`, `setFrame`,
`setContentSize`, `measure`, `setValue`, `composing`, `canFocus`, `focus`,
`present`, `theme` and the optional `reparent` and `scrollTo` (the runtime
moves the offset of a virtual list with it, after `setContentSize`). Each frame the runtime
reconciles the declared elements (`native.Spec` plus a `native.Value`)
against the native objects it made, keyed by 64-bit element ID, and hands
the backend a `native.Scene`: canvas layers interleaved with native views
in paint order, and the same for each native container. Events come back
through `Runtime.nativeEvent(id, event)`. `app.testing.NativeTree` is a
backend made of data, which the harness uses. The full description is in
`src/app/native.zig` and `docs/hybrid-design.md` §2 to §9.
