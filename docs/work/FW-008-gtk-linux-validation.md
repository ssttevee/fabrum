# FW-008: GTK 4 validated on Linux

- **Status:** Merged
- **Depends on:** FW-001
- **Branch:** `fw/008-gtk-linux-validation`

## Goal

Show that the GTK platform works on Linux on X11 and Wayland, with IME, HiDPI and AT-SPI, and fix what fails.

## Scope

- Run the GTK tests and a scripted session in the Linux container on X11 (Xvfb) and on Wayland (Weston headless).
- Real input on X11 with `xdotool`: clicks, keys, Tab focus, scrolling, a slider drag.
- IME preedit with ibus in a native text field and in a drawn text editor.
- `GDK_SCALE=2`: drawn content is sharp and native controls line up.
- Dump the AT-SPI tree of the native controls.
- Fix the known gaps: `GtkFixed` and wide labels, the label font size, whole-layer redraw if it costs too much.
- Record the results in `docs/platforms.md` and `docs/hybrid-design.md`.

## Acceptance criteria

- A script in `tools/linux/` runs the checks and exits 0.
- The results table in `docs/platforms.md` lists X11 and Wayland.

## Log

- 2026-12-01: Planned.
- 2026-12-01: A Codex child (design) gave the plan: a fixture program that
  prints state and control places, and a script that sends real input from
  outside. Decisions: the fixture prints `STATE` lines (the app state, the
  place of each control in window points, the focus, the pre-edit); the
  script uses `xdotool` on X11; the AT-SPI dump runs in a separate Python
  process; the checks run at `GDK_SCALE=2` and read a real screen capture.
- 2026-12-01: Added `test/gtk_linux_fixture.zig`, the build step
  `gtk-validate-fixture`, and read-backs in `gtk.automation` (`widgetInfo`,
  `widgetFont`, `contentInfo`, `composing`).
- 2026-12-01: **Faults found and fixed** (all in `src/app/platform/gtk/`):
  - A press on empty space did not reach drawn content. GTK 4.14 picks the
    host `GtkFixed` where no widget is. `canvas_under` treats that as the base
    canvas. Clicking a drawn editor with a native entry in focus did nothing
    before.
  - Tab skipped native text fields and spin buttons. `GtkEntry` is not
    focusable (its `GtkText` is). `focus_target` uses the editable delegate.
  - A drawn text input got no keys and no input method. The shell sent only
    Tab, Space and Return. Added key forwarding, a `GtkIMContext` (commit,
    pre-edit, caret place, reset when the text changes under it) and the host
    calls `key`, `text` and `input_caret`. AppKit has the same gap (its canvas
    `keyDown:` calls `super`). Not touched here.
  - A wrapping label in a frame shorter than its text overflowed the frame.
    `limit_label_lines` sets a line limit that fits the frame, with an
    ellipsis. `fabrum_gtk_fitting_size` lifts the limit to measure.
  - Keypad Tab moved backward (found in review).
- 2026-12-01: **Known gaps from the design record, measured.** A one-line
  label already ended with an ellipsis in its frame on Linux (GTK 4.14.5): the
  macOS finding did not reproduce. The label font equals the button font
  (`Sans 13.333px` on X11, `Cantarell 14.667px` in sway): the smaller font on
  macOS did not reproduce. `fabrum_gtk_damage_layer` redraws the whole layer
  and a draw of the 400 by 420 fixture takes about 0.2 ms (software Cairo,
  container on an Apple CPU). I kept the whole-layer redraw and added a check
  that fails over 40 ms.
- 2026-12-01: **Wayland input.** Headless Weston 13 has no `wl_seat`, no
  virtual pointer and no virtual keyboard (list in `weston-protocols.txt`).
  Real input is not possible there. Headless sway 1.9 has the virtual keyboard
  protocol, so `wtype` works. It has no pointer without an input device, so I
  wrote `tools/linux/validate/vptr.c`, a client for the wlroots virtual pointer
  protocol. The protocol XML is a copy of the part that the client uses (the
  Ubuntu `wlr-protocols` package does not exist). `wtype` makes a new virtual
  keyboard per call, and the window gets a leave and an enter each time. The
  IME sequences use one call with pauses (`wtype ni -s 2500 -k space`).
- 2026-12-01: **IME.** `ibus-daemon` and a Python engine
  (`validate/ibus_engine.py`): letters make a pre-edit, Space commits `日本`,
  Escape cancels. The native `GtkEntry` held the model during the pre-edit and
  committed once. The drawn editor showed the pre-edit apart from its text and
  committed. A commit from inside the engine's key handler gave
  `IBUS-WARNING ... Type 'h' is not supported` and no commit with ibus 1.5.29.
  The engine commits from an idle callback after it returns. I do not know if
  this is an ibus fault or a fault of the test engine. A real engine was not
  tested.
- 2026-12-01: **HiDPI.** `GDK_SCALE=2` on X11 and an output scale of 2 in sway
  and Weston. The fixture reports the window scale. A `GtkSnapshot` is not a
  proof of sharpness, so the X11 check reads a screen capture (`xwd`) and
  compares the left border of the native entry with the left border of the drawn
  editor: the same pixel column (16 at scale 1, 32 at scale 2) and the same width
  (1 pixel at scale 1, 2 pixels at scale 2). The canvas surface reports device
  scale 1: GSK records the drawing and replays it at the window scale.
- 2026-12-01: **AT-SPI.** `GTK_A11Y=atspi` with the session bus of the
  container. Buttons: `push button` with their label. Labels: their text. The
  text field, the slider and the scroll view have the roles `text`, `slider`
  and `scroll pane`. The text field and the slider have no accessible name.
  `atspi.txt` has the tree.
- 2026-12-01: **`failed command` in `zig build test`.** It is not a failure.
  The Zig build runner prints the command of a run step when the step wrote to
  standard error. Some unit tests write `(warn)` lines on purpose, and the
  runner prints the line after them. A compile error prints the same line.
  Described in `docs/development.md`. I did not change the tests.
- 2026-12-01: **x86_64 `pkg-config` failure** (orchestrator request, CI run
  46608495163). Zig stops at a flag it does not know (`-mfpmath=sse` in
  Ubuntu's `gtk4.pc`). `build.zig` now runs `pkg-config --cflags --libs` at
  configure time (`linkPkgConfig`) and passes `-I`, `-L`, `-l`, `-D` and
  `-framework` to the module. It reads backslash-escaped spaces. The x86_64
  container fails under Rosetta (`bss_size overflow` in Zig), so I tested with
  a wrapper `pkg-config` that adds `-mfpmath=sse -msse -msse2`: the old
  `build.zig` fails with the CI message and the new one builds. The macOS
  Homebrew GTK build and the Linux build pass. `test/compile/guide_project`
  uses the `fabrum` dependency, so it takes the same path. It was not built
  separately.
- 2026-12-01: CI: a new job `linux-input` runs `validate.sh --local --backend
  x11` (`continue-on-error`, snapshots as an artifact). `actionlint` is clean.
  It was not run on GitHub.
- 2026-12-01: **Measured.** `tools/linux/validate.sh` (6 runs: X11, Weston
  and sway at scale 1 and 2) takes about 2 minutes after the build and passed
  in four full runs in a row. The container ran on an Apple CPU (aarch64).
  `zig build test` passed on macOS (native, and `-Dplatform=gtk` with
  Homebrew GTK 4) and in the container (210 tests in the main run).
  `test-windows` and `test-overlays` pass under Xvfb in the container. New
  unit tests: GDK key symbol mapping and key code mapping.
- 2026-12-01: **Review** (Codex child, role review). Fixed:
  - P1: an IM session could move to another drawn input with the same
    generation. The session now also resets when the target changes.
  - P2: repeat detection held one key and cleared it on any release. It
    now keeps a set of held key codes and clears it when the window loses
    focus.
  - P2: the `pkg-config` parser ignored escaped spaces and `-framework`. Fixed.
  - P2: keypad Tab moved backward. Fixed.
  - P2: two checks (`wheel`, `slider`) read the state once before
    `wait_for`. They poll now.
  No finding was rejected.
- 2026-12-01: Merged into `trunk`. The AppKit gap (no key or IME path for drawn text input) went to FW-021. Orchestrator answer on the protocol XML: replace the hand-written `wlr-virtual-pointer-unstable-v1.xml` with the upstream file when one is at hand (follow-up); it works against sway 1.9 now. The x86_64 `pkg-config` fix waits for the next CI run.

## Follow-ups

- A run on a real Linux desktop (Q4: the container is enough for now): a
  window manager, Mutter or KWin, text-input-v3, a real IME (Anthy, Pinyin)
  with candidate windows, mouse hover.
- Accessibility of drawn content on GTK: FW-016.
- Accessible names for native text fields and sliders (the native specs have no
  label option). Add a `label` to the native spec and set the AT-SPI label.
- AppKit has no key or IME path for drawn text inputs either: its canvas
  `keyDown:` calls `super`. Port the GTK work (keys, `NSTextInputClient`).
- Weston has no input in headless mode. If real Weston input matters, try a
  Weston build with the `weston-test` plugin, or a Weston with a seat.
- The ibus warning on a commit from inside the key handler (see the log):
  find out if a real engine shows it.
- Run the x86_64 CI job and confirm `linkPkgConfig` there (the orchestrator
  pushes and checks).
- An x86_64 container run needs a real x86_64 host or QEMU (Rosetta fails on
  the Zig compiler).
