# FW-021: Keys and IME for drawn content on AppKit

- **Status:** Planned
- **Depends on:** none
- **Branch:** `fw/021-appkit-drawn-text-input`

## Goal

Give drawn content on AppKit the same key and text input path as GTK and Win32: key events, typed text, IME composition and the standard edit actions.

## Scope

- The AppKit canvas view (`src/app/platform/appkit/shell.m`) forwards only Tab, Space and Return today. It has no `NSTextInputClient`. So a drawn text editor gets no typed text and no IME on macOS.
- Forward key events to the runtime (`Runtime.key`), with the modifiers, as the GTK and Win32 hosts do.
- Implement `NSTextInputClient` on the canvas view for a focused drawn text input: `insertText:`, `setMarkedText:`, `unmarkText`, `markedRange`, `selectedRange`, `firstRectForCharacterRange:` from the drawn caret, `doCommandBySelector:` (map to `app.EditCommand` where the `Keymap` does not already handle the key). Feed text through `Runtime.textInput` and preedit as `TextInput.preedit`.
- Route the responder actions of the Edit menu (`copy:`, `cut:`, `paste:`, `selectAll:`, `undo:`, `redo:`) to drawn focus, so the menu bar and Cmd+C work for drawn editors and for a drawn text selection (FW-009).
- A raw key mode for a focused drawn element that wants every key (a terminal grid, FW-010), if FW-010 needs it first.
- Tests: native window tests that post key events and drive `NSTextInputClient` (as the existing tests drive the native text area with `setMarkedText:`), for a drawn text editor and for a drawn button.
- Manual check with the Japanese IME (Kotoeri) in a drawn editor; record it.
- Document it in `docs/platforms.md` ("AppKit").

## Acceptance criteria

- Typed text, a committed IME composition and Cmd+C, Cmd+V, Cmd+A, Cmd+Z reach a drawn text editor in an AppKit window (tests).
- The candidate window appears at the drawn caret (manual).
- `zig build test` passes.

## Log

- 2026-12-01: Planned, from the FW-008 report. The orchestrator confirmed that the AppKit canvas view `keyDown:` handles only Tab, Space and Return, and that there is no `NSTextInputClient`.

## Follow-ups

- None yet.
