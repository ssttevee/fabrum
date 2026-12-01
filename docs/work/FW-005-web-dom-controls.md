# FW-005: Web DOM controls

- **Status:** Planned
- **Depends on:** FW-003
- **Branch:** `fw/005-web-dom-controls`

## Goal

Give the web platform DOM-backed native controls for the common widget set.

## Scope

- Implement the `app.native.Backend` vtable in JS and Zig: button, checkbox, switch, slider, text field, text area, search field, secure field, progress, spinner, dropdown, radio group, stepper, label, scroll view.
- `setFrame` with absolute position; `measure` with an offscreen measure container.
- Stacking of DOM elements and canvas layers in `Scene` order.
- Controlled values and composition (`compositionstart` and `compositionend`), as in `docs/hybrid-design.md` §4.
- Focus chain with `tabIndex` and `focus()`; browser focus events go back to the runtime.
- Theme from CSS system colors and `prefers-color-scheme`.
- Document it in `docs/platforms.md`.

## Acceptance criteria

- The counter and a form example run with DOM controls in Chrome, Firefox and Safari on this Mac.
- A Japanese or Chinese IME composition in a text field does not lose text (manual check with the macOS IME, recorded in the log).
- A drawn overlay covers a DOM control and gets the clicks.

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
