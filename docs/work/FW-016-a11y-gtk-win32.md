# FW-016: Accessibility of drawn content: GTK and Win32

- **Status:** Planned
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

## Follow-ups

- None yet.
