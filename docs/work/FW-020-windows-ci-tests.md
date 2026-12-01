# FW-020: Windows desktop tests in CI

- **Status:** Planned
- **Depends on:** FW-011
- **Branch:** `fw/020-windows-ci-tests`

## Goal

Make the Windows desktop tests pass each time on the GitHub runner, and make them required in CI.

## Scope

- `native-win32-text-tests` is flaky on the runner: `FAIL phase=10 step=5: first request answered before queued request starts` (CI run 46612479001, two of three steps failed). Find the race and fix the test or the code.
- `native-win32-services-tests` fails on the runner: `FAIL case=native_file_select stage=waiting: real COM file result UTF8 conversion`. Find out if the runner cannot drive a real file dialog (then skip that case on CI with a clear reason, and keep it for a real desktop) or if it is a bug.
- The canvas error lines (`canvas presentation failed`, `canvas begin failed`) come from a test that injects device loss on purpose. Make that test not write error logs that look like failures, if that is simple.
- Move the steps that pass each time from the `windows-desktop` job into the required `windows` job. Keep the job for the rest.

## Acceptance criteria

- Three CI runs in a row are green for the required Windows steps.
- `docs/development.md` lists which Windows tests CI runs and which need a real desktop.

## Log

- 2026-12-01: Planned, from CI run 46612479001. Passed on the runner: single-window, overlay, theme, metrics, controls, widgets (in one step), capture and rendering (before the services failure stopped the chain).

## Follow-ups

- None yet.
