# FW-014: Accessibility of drawn content: core, web and AppKit

- **Status:** Planned
- **Depends on:** FW-004, FW-005
- **Branch:** `fw/014-a11y-core-web-appkit`

## Goal

Make drawn content accessible: semantics, an accessibility tree, and bridges for the web and AppKit.

## Scope

- Semantics in declarations: role, label, value, states, actions.
- Drawn widgets and text set their semantics.
- A tree for each frame, with changes for the platform.
- Web bridge: an ARIA DOM mirror for drawn content.
- AppKit bridge: `NSAccessibilityElement` children of the host view.
- Virtual list row counts.
- `Harness` queries by role and label.
- Document it in `docs/app.md` and the design record.
- A keyboard exit policy for drawn focus on the web: Tab must be able to leave the host element (from FW-003).
- Reuse `Runtime.focusWraps` (from FW-005) for the Tab exit from drawn focus.

## Acceptance criteria

- VoiceOver reads and presses a drawn button and reads a rich text paragraph on macOS and in Safari (manual, recorded in the log).
- Harness tests for the tree and its changes.

## Log

- 2026-12-01: Planned.

## Follow-ups

- GTK and Win32: FW-016.
