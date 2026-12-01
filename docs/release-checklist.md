# Release checklist

This page lists the checks that a person must do before a release tag. The
automated tests cannot do them. They need a screen, a real input method, a
real phone or a screen reader.

Do the automated checks first. Do the manual checks after that. Write the
result of each check in the table at the end of this page, or in the log of
the release work item.

## Before you start

1. Merge `trunk` into the release branch. Push it.
2. Merge FW-024 (the web tests on Linux CI), or the `web` job stays red.
   Wait for CI. All required jobs must be green on the commit that you tag:
   `linux`, `linux-input`, `web`, `macos` and `windows`.
3. Run these commands on the Mac. Zig 0.17.0 is required.

   ```sh
   zig build test
   zig build web
   zig build test-web-node
   zig build test-web
   zig build test-windows
   zig build test-appkit-a11y
   tools/linux/run.sh zig build test -Dplatform=gtk
   ```

4. Check that `build.zig.zon` says `.version = "0.1.0"`. Check that
   `CHANGELOG.md` has the date of the tag.
5. Check that the Pages site is live: <https://ssttevee.github.io/fabrum/>.

For each manual check, record the date, the machine, the OS version, the
browser or the input method, the result (pass, fail or skip), and a link to an
issue for each failure.

## 1. Web examples in Safari.app (FW-003)

The Playwright WebKit build is a stand-in for Safari. Safari.app was never
driven by a person.

1. Run `zig build web`.
2. Make a folder `/tmp/fab/sub/dir` and copy `zig-out/web` into it. Serve
   `/tmp/fab` with `python3 -m http.server 8765`. Use another port if 8765 is
   busy. This checks that the site works under a path prefix.
3. Open `http://localhost:8765/sub/dir/counter/` in Safari.app.
4. Click the buttons. Check that the count changes.
5. Press Tab. Check that the focus ring moves. Press Space on a button.
   Check that it acts.
6. Check that the text is sharp on a Retina screen.
7. Open the other examples from `index.html`: `form`, `long_list`,
   `transcript`, `services`, `fetch`, `grid`, `stream` and `phone`. Check
   that each one loads, that the controls work and that the console shows no
   error (Develop menu, Show JavaScript Console).
8. Switch macOS to dark mode. Check that the counter changes its colors.
9. Open <https://ssttevee.github.io/fabrum/> and repeat steps 3 to 7 there.

## 2. Web input method in Chrome and Safari.app (FW-005)

You need the macOS Japanese input source (Kotoeri, Hiragana). Add it in
System Settings, Keyboard, Input Sources.

Repeat each step in Google Chrome and in Safari.app. Use the `form` example,
served as in section 1.

1. Click the name field (a DOM text field). Switch to the Japanese input
   source.
2. Type "nihon". Check that the underlined "にほん" shows in the field.
3. Press Space to convert. Press Return to commit. Check that the field shows
   "日本" and that no text is lost.
4. Type "nihon" again. Press Escape. Check that the composition goes and the
   text before it stays.
5. Do steps 2 and 3 in the text area.
6. Open the `transcript` or `phone` example. Click a drawn text editor. Do
   steps 2 and 3 there. Check that the candidate window opens next to the
   caret. (FW-023 makes the mirror work in desktop browsers.)
7. Switch back to the ABC input source. Check that typing and Backspace work.

## 3. Kotoeri in a drawn text editor on AppKit (FW-021)

Use an app that has an `app.drawn.textEditor` and a native text field. Do not
use the test program, because it closes its window by itself.

1. Add the Japanese input source (Kotoeri, Hiragana).
2. Click in the drawn editor. Type "nihon". Check the underlined marked text
   "にほん" inside the editor.
3. Check that the candidate window opens at the drawn caret, below the line
   of text. Type more. Check that the window follows the caret.
4. Press Space to convert, Return to commit. Check that the editor shows
   "日本" and no marked text stays.
5. Type "nihon". Press Escape. Check that the marked text goes and the text
   before it stays.
6. Type "nihon". Click in a native text field. Check that the marked text
   does not move to the field and that the drawn editor shows no marked text.
7. Scroll the window so that the editor moves. Type "nihon". Check that the
   candidate window is at the new caret place.
8. Press Cmd+C, Cmd+X, Cmd+V and Cmd+Z in the editor. Check that the Edit
   menu items are enabled. Check that they are disabled when a drawn button
   has focus.

The same list is in [platforms.md](platforms.md#keys-and-input-methods).

## 4. The `phone` example on real phones (FW-013, FW-012)

You need an iPhone with Safari and an Android phone with Chrome. Serve the
site over `https://`: use the Pages site, or a tunnel to a local server.
The full list is in
[platforms.md](platforms.md#manual-checklist-android-chrome-and-ios-safari).
Do it on both phones.

1. Open the Counter and the Services example.
2. Install the app. On Android, use "Install app" in the menu. On iOS, use
   Share, then "Add to Home Screen". Check that it opens with no address bar.
3. Turn on airplane mode. Close the app. Open it again. Check that it loads
   and runs.
4. Check taps, a long press, and a drag in the long list. Check that a double
   tap does not zoom the page.
5. Open the `phone` example, in the browser tab and installed. Tap the
   message field at the bottom. Check that the keyboard opens in the same tap,
   that the field is above the keyboard and that the page does not zoom.
6. Type with the default keyboard. Accept a suggestion from the predictive
   bar. Check that the text changes.
7. Type with an input method (Japanese or Pinyin on iOS; Gboard glide or
   voice on Android). Check that the composition shows and that one commit
   follows. Press Backspace on the committed text.
8. Press Backspace until the field is empty. Press Return. Check that the
   text goes to the log and that the keyboard stays.
9. Tap the notes field. Check that the keyboard stays and that Return makes
   a new line.
10. Tap in the middle of a text. Check that the caret moves there. Do a long
    press. Check that it selects a word.
11. Hide the keyboard. Check that it does not come back until you tap the
    field.
12. Rotate the phone with the keyboard open. Check that the field stays
    visible.
13. Check the safe area in portrait and in both landscape directions: no
    text or field under the notch, the home bar or the rounded corners. Check
    the `fetch`, `form`, `services`, `long_list` and `transcript` examples.
14. Open the `transcript` example. Long press a message. Check that a word
    is selected, that the handles move the selection and that the copy menu
    gives the text (FW-012).
15. In the Services example, check Copy and Paste, the file chooser, and the
    Back button after "Push URL".
16. Deploy a new build. Open the app, close it and open it again. Check that
    the new build runs.

## 5. VoiceOver (FW-014)

### macOS window

Build an AppKit app that has drawn widgets and a drawn rich text paragraph
with a link. The window that `zig build test-appkit-a11y` opens works if you
stop it at the first step. Press Command-F5 to start VoiceOver.

1. Press Control-Option-Right until VoiceOver reads the drawn button. Check
   that it says the role and the name. Press Control-Option-Space. Check that
   the button acts (the click count rises).
2. Move to the rich text paragraph. Check that VoiceOver reads the paragraph,
   then the link `the docs` as a link. Press Control-Option-Space on the link.
   Check that the link handler runs.
3. Move to the slider. Interact with it (Control-Option-Shift-Down). Press Up
   and Down. Check that the value changes and that VoiceOver reads it.
4. Move into the list. Check that VoiceOver reads the rows and that the rows
   have "n of 500" in their help text.

### Safari

1. Run `zig build web`. Serve it as in section 1. Open the `form` example,
   with the start option `controls: false` so that it draws every widget.
   In the served copy of `form/index.html`, add `controls: false` to the
   options of the `start` call.
2. Start VoiceOver. Open the page.
3. Check that VoiceOver reads the same roles and names as the Chrome snapshot:
   checkbox, switch, textbox, slider, spinbutton, radio in a group,
   progressbar and a button `Save`. Press Control-Option-Space on `Save`.
   Check that it presses the button.
4. Press Tab. Check that focus goes through the drawn elements and then to
   the next element of the page. Check that VoiceOver follows the focus.

## 6. Windows (FW-011)

You need a Windows machine. No CI runner and no Mac can do these checks. The
list is also in [platforms.md](platforms.md#win32-manual-checklist). Mark each
line with the date and the Windows build.

Input methods:

1. Add the Microsoft Japanese IME. Type "nihon" in a native text field. Check
   the preedit, the candidate list and the commit of "日本".
2. Do the same in a drawn editor. Check the underlined preedit, the cursor
   inside it and the replacement of a selection.
3. Add the Microsoft Pinyin IME. Type "zhongwen" in a native field and in a
   drawn editor. Pick the second candidate with the number key.
4. Press Escape during composition. Check that the text before it stays.
5. Scroll a drawn editor that has a long document. Start a composition. Check
   that the candidate window is below the caret. Scroll during the
   composition.
6. Put the editor in a native scroll view. Repeat step 5.
7. Move the window to the edge of the screen. Check that the candidate window
   stays on the screen.

Monitors with different scale:

1. Set one monitor to 100% and one to 150%. Drag the window from one to the
   other. Check the size, the fonts, the controls and the sharpness of the
   drawn text.
2. Do the same with a scroll view that has native controls, scrolled to the
   middle. Check that native and drawn content stay aligned.
3. Open a message dialog, a text dialog and a popup menu on each monitor.
   Check the size and the place.
4. Change the scale of one monitor in Settings while the window is open.
5. Start a composition. Move the window to the other monitor. Check the
   candidate window.

Appearance:

1. Turn on a high contrast theme. Check text fields, labels, switches, search
   fields, spinners and drawn text. Turn it off again.
2. Open one window with `dark = true` and one with `dark = false`. Check all
   widget kinds and the title bar.
3. Check the switch and the spinner in both themes. Check that the clear
   button of a search field is readable.
4. Check rich text in a drawn paragraph: italic, bold, a link, a background
   and an underline, all on one baseline.

Then run these on the Windows machine and keep the output:

```sh
zig build test
zig build test-windows
zig build test-win32-services
```

## 7. Orca and Narrator (FW-016)

FW-016 (accessibility of drawn content on GTK and Win32) is in 0.1.0. The
automated checks pass in the Linux container (AT-SPI) and on the CI Windows
runner (UI Automation). These checks need a person with a screen reader.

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
10. Write the date, the Windows build and the result in the table below.

## 8. Other manual checks that are still open

These checks come from the work item logs. They are not blockers for the tag,
but run them if you have time.

- AppKit: drag the scroll bar of the `long_list` example while the stream
  runs. Check that the list does not fight the drag (FW-007).
- AppKit: do a real mouse drag, a double click and a drag past the edge in the
  `long_list` example, and check the selection (FW-009).
- AppKit: type in the `grid` example with real keys (FW-010).
- GTK and Win32: check the list and the selection by hand (FW-007, FW-009).
- Windows: run `test-windows` once on a real desktop and read the output of
  `native_file_select` (FW-020).

## Result table

| Check | Date | Machine and OS | Browser or input method | Result | Issue |
|---|---|---|---|---|---|
| 1. Safari.app examples | | | | | |
| 2. Web IME, Chrome | | | | | |
| 2. Web IME, Safari.app | | | | | |
| 3. Kotoeri on AppKit | | | | | |
| 4. iPhone, Safari | | | | | |
| 4. Android, Chrome | | | | | |
| 5. VoiceOver, macOS window | | | | | |
| 5. VoiceOver, Safari | | | | | |
| 6. Windows, IME | | | | | |
| 6. Windows, monitors | | | | | |
| 6. Windows, appearance | | | | | |
| 7. Orca and Narrator | | | | | |
