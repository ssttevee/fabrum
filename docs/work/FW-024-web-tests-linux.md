# FW-024: Web tests green on Linux CI

- **Status:** Planned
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

## Follow-ups

- None yet.
