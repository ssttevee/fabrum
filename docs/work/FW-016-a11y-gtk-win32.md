# FW-016: Accessibility of drawn content: GTK and Win32

- **Status:** Merged
- **Depends on:** FW-014, FW-008, FW-011
- **Branch:** `fw/016-a11y-gtk-win32`

## Goal

Bridge the accessibility tree of FW-014 to GTK and Win32.

## Scope

- GTK: `GtkAccessible` objects for drawn nodes.
- Win32: UI Automation fragment providers for drawn nodes.

## Acceptance criteria

- Orca (in the container, through AT-SPI) and Narrator or Accessibility Insights read a drawn button and a rich text paragraph (recorded in the log).

## Log

- 2026-12-01: Planned.
- 2026-12-01: Plan from a Codex child (design role). It could not read the container, so
  it used the GTK 4.14.5 source. I checked the same source and the container headers.
  Decisions:
  - **GTK 4.14 has no custom accessible that gets the Action interface.** In
    `gtkatspiaction.c`, `gtk_atspi_get_action_vtable` returns a vtable for `GtkWidget`
    only. A plain `GObject` that implements `GtkAccessible` shows no `doAction`. The plan
    from the child suggested a spike with a button proxy. The spike showed a simpler way:
    each node is a `GtkWidget` subclass (`FabrumNode`) that draws nothing, with GActions
    in an action group. `widget_handle_method` lists the enabled actions of the widget
    muxer and runs them with `gtk_widget_activate_action`.
  - **`gtk_accessible_platform_changed` is private in GTK 4.14** (it is public in 4.18).
    A custom accessible cannot send a focus change. So the focused node has real GTK
    focus: the window sends the focus events of its focus widget.
  - **`posinset` and `setsize` are not in the AT-SPI export of 4.14.** The row gets the
    description "n of m", as AppKit gets its help text.
  - **Win32:** C++ COM in `win32/a11y.cpp`, like `file_dialog.cpp`. Zig 0.17 has the
    headers (`uiautomation.h`) and the import library (`uiautomationcore`), so it builds
    for `x86_64-windows` with no change to the toolchain.
- 2026-12-01: GTK bridge (`src/app/platform/gtk/shell.c`, `gtk.zig`):
  - `FabrumCanvas` (a `GtkDrawingArea`) is every canvas layer. The one of layer 0 holds the
    nodes. It places the children at the node frames and starts the tree at the first
    query of a client (`get_first_accessible_child`).
  - `FabrumNode`, `FabrumTextNode` (`GtkAccessibleText`) and `FabrumRangeNode`
    (`GtkAccessibleRange`). The nodes are kept by ID in a hash. Each frame with a diff
    updates the widgets: new nodes, order, parents, label, value, states, level, set
    place, actions. A node whose role changed gets a new widget. A removed node is
    unparented. GTK sends the children-changed and property events.
  - Native placeholders are skipped, and what is inside goes to the nearest drawn parent.
    A node with a native ID and its own role (the list in a native scroll view) is a normal
    node.
  - `WindowAutomation.accessibilityEnable`, `accessibilityDump`, `accessibilityPerform`.
  - Fixture `test/gtk_a11y_fixture.zig`, checks in `tools/linux/validate-session.sh`
    (group `drawn`) and the client `tools/linux/validate/atspi_drawn.py`.
- 2026-12-01: GTK checks that pass (container, GTK 4.14.5), group `drawn`, see the table in
  "GTK results" below.
- 2026-12-01: Win32 bridge (`src/app/platform/win32/a11y.cpp`, `shell.zig`, `win32.zig`):
  - The base canvas answers `WM_GETOBJECT` with a fragment root. Fragments have Invoke,
    Toggle, Value, RangeValue, SelectionItem, ExpandCollapse and ScrollItem. Properties:
    control type, name, enabled, focusable, offscreen, automation ID, help text, set place,
    heading level. Events: structure, property, focus. COM threading for all objects.
  - Test `test/native_win32_a11y.zig` with a UI Automation client
    (`test/win32_a11y_probe.cpp`) on a worker thread. `build-win32-a11y` compiles it and
    `test-win32-a11y` runs it. I added it to the `windows-desktop` job (not required) and
    the compile step to the `windows` job.
  - **Not run on Windows.** I have no Windows machine. Everything compiles and links for
    `x86_64-windows`. The COM code, the threading and the test are unverified at run time.
- 2026-12-01: `zig build test` and `zig build test -Dplatform=gtk` pass on the Mac. All
  `build-win32-*` steps and `check-win32-policies` build for `x86_64-windows`. One run of the
  GTK tests showed a failed test process while two builds ran in parallel. The same command
  passed again on its own.

### GTK results

`tools/linux/validate.sh --no-build`, all backends and both scales (container, GTK 4.14.5),
after the review fixes: all checks pass. The group `drawn` has 6 checks: tree (roles, names,
interfaces, paragraph text, row descriptions), press a button, press a check box, set a
slider, press a link, focus. All pass on X11, sway and Weston at scale 1 and 2, except the
focus check on sway and Weston: the window is not active there, so GTK gives no focused
state. That check is skipped, and `doAction focus` must still work (it does). The older
checks (layout, scale, atspi, input, ime, perf) also pass. A first run failed the `input`
group because the second fixture window took the X focus. The `drawn` group now runs last
and kills its fixture.

### Manual checks that are open

They need a person, a screen reader and (for Windows) a Windows machine.

**Orca on Linux (GTK).** Use a real desktop session (GNOME on X11 or Wayland), not the
container.

1. Install Orca and AT-SPI (`sudo apt install orca at-spi2-core`). Turn on the screen
   reader: `gsettings set org.gnome.desktop.a11y.applications screen-reader-enabled true`.
   Start Orca (`orca &`).
2. Build the fixture: `zig build gtk-a11y-fixture -Dplatform=gtk`. Start
   `zig-out/bin/gtk-a11y-fixture`. A window "fabrum-gtk-a11y" opens.
3. Click on the window title. Press Tab or use the Orca key (Insert) with the flat
   review keys (Insert + Numpad 7 and 9 move by line) to move to the drawn button. Check
   that Orca says "Press, push button".
4. Run `zig-out/bin/gtk-a11y-fixture` in a terminal and watch the `STATE` line. Use the
   Orca command "click on the current item" (Insert + Numpad Slash on the numeric keypad,
   or Orca key and the Slash key on a laptop layout). Check that `clicks` goes from 0 to 1.
5. Move to the line "Read the docs now". Check that Orca reads the whole paragraph. Check
   that it then reads "the docs, link". Do "click on the current item" on the link. Check
   that `links` goes to 1.
6. Move to the slider. Check that Orca says "Volume, slider" with the value (50). Do the
   same with the check box "I agree" (state not checked, then checked after the click).
7. Move into the list "Names". Check that Orca reads each row ("Row 3, 4 of 200").
8. Press Tab. Check that Orca follows the focus from the drawn button to the next drawn
   element and then to the native text field.
9. Run `accerciser` as a second view: select the drawn button and check the role, the
   interfaces (Action, Component) and the action `fabrum.press`.
10. Write the date, the distribution, the GTK version and the result here.

**Narrator and Accessibility Insights on Windows.** Use Windows 10 or 11.

1. Build: `zig build build-win32-a11y -Dtarget=x86_64-windows` on any machine. Copy
   `zig-out/bin/native-win32-a11y-tests.exe` to the Windows machine, or build there with
   `zig build test-win32-a11y`.
2. First run `zig build test-win32-a11y` on the Windows machine. It should print
   `native-win32-a11y PASS`. If it fails, the message says which UI Automation call.
3. For the manual check, build an example with drawn widgets, for example
   `zig build run` of an example with `drawn.button` (`examples/` has some), or change the
   test to stop after the first steps: leave the window open by removing the `quit` step
   at the end of `client` in `test/native_win32_a11y.zig`.
4. Start Narrator (Windows key + Control + Enter). Click the app window. Press Caps Lock
   + Right Arrow (or Tab) to move. Check that Narrator says "Press, button" for the drawn
   button, "I agree, check box, not checked" for the check box and "Volume, slider, 50"
   for the slider.
5. Press Caps Lock + Enter (or Space) on the drawn button. Check that the app counts
   the click.
6. Move to the paragraph. Check that Narrator reads "Read the docs now", then "the docs,
   link". Press Caps Lock + Enter on the link. Check that the link handler runs.
7. Move into the list. Check that Narrator reads the row text and the position (the help
   text "3 of 200").
8. Press Tab. Check that Narrator follows the drawn focus.
9. Download Accessibility Insights for Windows. Start it, choose "Live inspect", then
   press F7 and point at the drawn button (or press Control-Shift-F... as the tool shows).
   Check the control type (Button), the name (Press), the bounding rectangle (it must
   frame the button on the screen), the patterns (Invoke) and the properties
   (IsKeyboardFocusable true, HelpText for list rows). In the "Events" view check that a
   click raises structure and property events. Use the "Tests" tab (FastPass) and check
   that it reports no error for the drawn nodes.
10. Write the date, the Windows build and the result here.

### Review (Codex child, `git diff trunk...HEAD`)

Fixed:
- Win32: `Fragment::QueryInterface` did not answer the pattern interfaces. It does now.
- GTK: a removed node stayed in the table if another reference held it. It now leaves the
  table and loses its window pointer at once.
- GTK: checked, selected and expanded states, value properties and the set place were not
  reset when the node lost them. They are reset now.
- Win32: `CoInitializeEx` had no `CoUninitialize`. The state now balances it.

Rejected: none. The review found no error in the refcounts of the GTK move and role change
paths, the struct layout (`long` is 32 bits on both sides), the thread rules or the glue.
- 2026-12-01: Merged into `trunk`. CI run 46703569438 on the branch: `test-win32-a11y` passed on the GitHub Windows runner (button, check box, slider, paragraph, link, list, focus, hit test, native sibling), and the GTK drawn checks passed in the `linux-input` job. The orchestrator copied the Orca and Narrator steps to `docs/release-checklist.md` and updated the change log, the README and the roadmap. `test-win32-a11y` moves to the required `windows` job after more green runs.

## Follow-ups

- Win32: run `test-win32-a11y` on Windows and fix what it finds. The COM threading, the
  merge with native child windows and the focus events are the likely places.
- Win32: add the Text pattern (`ITextProvider`) for rich text, so that Narrator moves by
  word and line, and reads links inside a paragraph.
- Win32: splice native child windows into the order of the drawn nodes. UI Automation
  gives the drawn fragments of the root and the child windows as siblings in its own
  order. A per-window provider (`WM_GETOBJECT` on each native control) could place them.
- GTK: give a native widget its place between drawn nodes. The native widgets are in
  the `GtkFixed` after the base canvas, so they come after all drawn nodes.
- GTK: when GTK 4.18 is the floor, use `gtk_accessible_platform_changed` so that the
  focus does not need real GTK focus on the node, and use `GtkAccessibleText` extents
  (4.16) for the character geometry.
- GTK: `GtkAccessibleText` with the text ranges of links, and the `posinset` and
  `setsize` attributes when GTK exports them.
- GTK: the tree turns on at the first query on the base canvas. A client that reads
  only native widgets never turns it on. This is as intended.
- A window with the tree on in a document (scrolled) canvas: the nodes are all children
  of layer 0, in window coordinates. This follows from the tree. A check in a scroll view
  with a drawn list is open.
