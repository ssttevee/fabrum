# FW-021: Keys and IME for drawn content on AppKit

- **Status:** Merged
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
- 2026-12-01: A Codex child (design) gave the plan. Decisions:
  - **Taken:** host callbacks `key`, `text`, `input_caret` as in GTK, with the same caret geometry code. The caret rectangle goes through the layer view to screen coordinates (`convertRect:toView:nil`, then `convertRectToScreen:`), so scroll views and moved windows work.
  - **Taken:** each key goes once. A key that types text goes to `interpretKeyEvents:` first. A command key goes to `Runtime.key` first. During a composition, the input method gets all keys.
  - **Changed:** the child asked for a live snapshot of the editor text and selection for `selectedRange` and `attributedSubstringForProposedRange:`. The view mirrors only the marked text instead. The runtime does not expose the editor text to hosts, and GTK and Win32 do not need it. Reconversion is a follow-up.
  - **Changed:** the child asked for `.command` for all Edit actions and a capability query. One `edit_state` callback (text input focus, drawn selection) validates the menu. It is enough for the six actions.
- 2026-12-01: Added to `shell.m` and `appkit.zig`:
  - Host callbacks `key`, `text`, `input_caret`, `edit_action`, `edit_state`, and the key code tables (`keyOf`, `physicalOf`).
  - `FabrumCanvasView` (layer 0) is now an `NSTextInputClient` and implements `copy:`, `cut:`, `paste:`, `selectAll:`, `undo:`, `redo:` with validation. It ends a composition after a frame when the text input loses focus or its `input_generation` changes.
  - `Runtime.hasTextSelection`.
  - Tab, Space and Return no longer have special code in the view. `Runtime.key` handles them. Tab with no drawn focus still calls `host.tab`.
- 2026-12-01: Added `test/native_appkit_input.zig` (`zig build test-appkit-input`, part of `test-windows`). It posts real `NSEvent` keys through the window and calls the `NSTextInputClient` methods. It covers typed keys, marked text with UTF-16 and UTF-8 ranges, commit, cancel, `unmarkText`, the candidate rectangle, Backspace, Cmd+A, `copy:`, Cmd+X, Cmd+V, `undo:`, menu validation, Space (click on release), Return, Cmd+A and Cmd+C on a drawn selection, and Tab to a native field that keeps its keys.
- 2026-12-01: Test findings:
  - A synthetic click on a native `NSTextField` blocks the main thread (the mouse tracking loop waits for real events). The test uses Tab to reach the native field.
  - The test window is not the key window, so `performActionForItemAtIndex:` and menu validation find no target. The automation sends actions and validates items along the responder chain from the first responder.
  - The built-in menu bar items have no title. Only the submenu has one. The new automation finds a menu by the submenu title. The old `chooseMenu` finds only top-level items by title.
- 2026-12-01: Results: `zig build test` passes (AppKit and `-Dplatform=gtk`). `zig build test-windows` passes (`native-single-window`, `native-appkit-input`, `native-windows`).
- 2026-12-01: A Codex child (review) found three points:
  - **Fixed:** after a focus move to another text input, the view sent the empty pre-edit to the new input. The runtime already drops the old pre-edit on a focus change (`cancelTextFocus`). The view now sends the cancel only when the target did not change.
  - **Fixed:** Select All was off before any text was selected, so the menu item did not start a selection. It is now on while the canvas has focus. The test checks it.
  - **Rejected:** printable keys do not reach `Focus.on_key` and `Ui.shortcut` while a drawn editor has focus. The input method must see them first, as in GTK (`GtkIMContext` first). Keys with Command or Control, and named keys, do reach the runtime first.
- Open (manual): the check with the Japanese IME (Kotoeri). The steps are in `docs/platforms.md`, "AppKit", "Keys and input methods". Nobody ran them: the agent cannot see the screen.
- 2026-12-01: Merged into `trunk` (a conflict in `build.zig` with the FW-019 test step; the window tests now run in a chain). Orchestrator answers: FW-010 decides on a raw key mode, with `Focus.on_key` as the first choice. Printable keys that go to the input method first are accepted, as on GTK. The manual Kotoeri check goes on the release checklist (FW-017).

## Follow-ups

- Manual Kotoeri check (see above).
- Reconversion and surrounding text for the input method: the runtime needs an API for the editor text and selection.
- Selectors the `Keymap` does not know (for example Control-D) go to `doCommandBySelector:` and nothing handles them.
- A raw key mode for a terminal grid (FW-010): `Focus.on_key` already gets every key first. Add a flag if FW-010 needs more.
- Unmodified printable keys go to the input method first, so `on_key` of an editor does not see them. A raw key mode can change this.
- `performKeyEquivalent:` on the canvas, so that app shortcuts on Cmd+C and Cmd+V can win over the Edit menu. Today the menu has them.
- `native-appkit-input` failed once on the shared desktop of the build machine (`expected 'ab', got 't ab'`) and passed three times alone. The test posts real key events, so keys from other processes can reach its window. Run it on an idle desktop, or make the test ignore events it did not post.
