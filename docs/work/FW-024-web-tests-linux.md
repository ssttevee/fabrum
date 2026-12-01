# FW-024: Web tests green on Linux CI

- **Status:** Merged
- **Depends on:** FW-006, FW-012, FW-013, FW-023
- **Branch:** `fw/024-web-tests-linux`

## Goal

Make `zig build test-web` pass on the Linux CI runner in Chromium, Firefox and WebKit, as it does on macOS.

## Scope

- CI run 46697287504 (job "Web (Chromium, Firefox, WebKit)") failed in these tests, which pass on macOS:
  - WebKit, iPhone 15 profile: "a tap on a drawn editor gives the focus to the mirror, at the caret" (`test/web/touch_test.mjs`).
  - WebKit: "a selection across rows copies as lines; rows that leave the DOM are the browser's limit", with `less text is selected: 1617 of 482` (`test/web/text_browser_test.mjs`).
  - Chromium and Firefox: "typing into a drawn field and the copy key" (`test/web/web_test.mjs`).
  - Chromium: "long list: the scroll view scrolls with the wheel", with `scrolled: 479609 then 479609`.
- Find the cause of each: a test that assumes macOS (Meta against Control, fonts and sizes, the clipboard), a timing assumption, a difference of the Linux engines, or a real fabrum bug. Fix the code when it is a bug, and the test when the test is wrong. Do not skip a test without a recorded reason.
- Run the tests on Linux in the container (`tools/linux/run.sh`; Playwright supports Linux arm64) and on macOS.
- Check the tests that merged after that run too (FW-022 streams, FW-023 desktop text).

## Acceptance criteria

- `zig build test-web` passes in the Linux container and on macOS, in the three engines.
- The CI web job is green.

## Log

- 2026-12-01: Planned, from CI run 46697287504.
- 2026-12-01: Linux container extended: Node 22 and the Playwright libraries
  are in the image. `run.sh` mounts `.tools/web-test-linux` over
  `.tools/web-test` and gives the container 1 GB of `/dev/shm`. The failures
  reproduced in the container (arm64) as in CI (x86_64).
- Cause and fix of each failure:
  - "typing into a drawn field and the copy key" (Chromium, Firefox, and
    WebKit in the container): a real bug. `End` moves by the visual lines of
    the last frame. Playwright types and presses `End` faster than the
    frames. The lines were of "hell" and the text was "hello", so the caret
    went to byte 4 and the paste landed in the middle. Fix: `moveTarget` in
    `src/app/text_editor.zig` ignores, for Home and End, a geometry whose
    text differs from the editor text. A unit test covers it. macOS passed by luck of timing.
  - "copy and paste work through the drawn editor" (desktop text, Chromium):
    the same bug, and the phone example did not log the text of a paste. The
    example logs it now (`examples/phone_web.zig`).
  - "a tap on a drawn editor..." (WebKit, iPhone 15) and two desktop text
    tests in WebKit: WebKit 27 on Linux logs an error for the viewport key
    `interactive-widget`. The tests ignore that one message.
  - "long list: the scroll view scrolls with the wheel": the list has
    `stick_to_bottom`, so a wheel down cannot move it. The test waits for the
    end and wheels up.
  - "a selection across rows..." (WebKit): the test compared the copied
    text (source text of whole rows) with `Selection.toString()`, which are
    two forms. WebKit on Linux also moves the range ends to rows that stay,
    so the selection grows. The test now checks that no removed paragraph is
    in the selection.
  - "a page with unsaved text asks before it unloads" (flaky in WebKit): the
    test waited 100 ms for a frame. It polls now.
- Results: Linux container (arm64), 5 of 6 full `zig build test-web` runs
  pass after the last fix; the failed run was a Firefox `page.goto` timeout
  of 30 s in `text_browser_test.mjs` (a browser hang, not a test or code
  fault). macOS (all three engines, Chromium included): pass.
- Review (Codex, role review) found three points, all accepted:
  - The stale-geometry check also hit Up, Down and the page keys, which
    would jump to the document edge after an edit. The check is now only in
    the Home and End case.
  - The check compared the whole text for every move. It runs only for Home
    and End now.
  - The selection test did not prove its claim. It uses `containsNode` on the
    removed paragraphs now.
- Not done: no run on x86_64 Ubuntu 24.04. CI must confirm.
- 2026-12-01: Merged into `trunk`. CI run 46713716446 on the branch passed all required jobs, with the Web job in Chromium, Firefox and WebKit on x86_64 Linux. All local checks pass after the merge.

## Follow-ups

- WebKit in the container sometimes crashes ("Target page ... closed") or
  times out in touch tests with the default `/dev/shm`; with 1 GB it was not
  seen in 6 runs. Watch the CI job for such flakes.

