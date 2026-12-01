# FW-008: GTK 4 validated on Linux

- **Status:** Planned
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

## Follow-ups

- A run on a real Linux desktop (Q4: the container is enough for now).
- Accessibility of drawn content on GTK: FW-016.
