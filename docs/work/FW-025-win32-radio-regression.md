# FW-025: Win32 radio test fails on trunk

- **Status:** In progress
- **Depends on:** FW-016, FW-022, FW-023
- **Branch:** `fw/025-win32-radio-regression`

## Goal

Make the required CI job `windows` green again on `trunk`.

## Scope

- CI run 46716451515 on `trunk` (twice, with a rerun): `native-win32-controls FAIL: native radio check state matches controlled selection` (step "Controls tests" in the `windows` job).
- The test passed on the FW-016 branch (run 46703569438, without FW-022 and FW-023) and on the FW-024 branch (run 46713716446, with FW-022 and FW-023 but without FW-016). So the fault comes from FW-016 (the UI Automation provider, `src/app/platform/win32/a11y.cpp`, COM init, `WM_GETOBJECT`, the a11y tree on Win32) together with FW-022 (stream imports: changes in `src/app/runtime.zig` and `src/app/task.zig`, `Core.tryEnqueue`, `requeue`) or FW-023.
- Find the cause, fix the code (not the test, unless the test is wrong), and add diagnostics to the test so a failure prints the expected and actual radio state.

## Acceptance criteria

- The `windows` CI job is green on the branch and then on `trunk`.

## Log

- 2026-12-01: Planned, from CI run 46716451515.

## Follow-ups

- None yet.
