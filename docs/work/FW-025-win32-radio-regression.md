# FW-025: Win32 radio test fails on trunk

- **Status:** Merged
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
- 2026-12-01: Log of run 46716451515: `radio phase=3 item=0 checked=1 expected=2`. A Codex design child agreed with the analysis below.
- Cause: in phase 3 the handler rejects the click. The native radio keeps the click until the next frame writes the model value back.
- The probe ran before that frame. The test passed only when the frame came first. Extra frame and message traffic from FW-016 changed the timing.
- Fix 1 (library): `win32.zig` `event` now posts a frame request after each native event except focus.
- Fix 2 (test): phase 3 waits (at most 200 ticks) until the radios match. A failure prints each `BM_GETCHECK` value and the model state.
- CI run 46720845308 (head daa9c99): the `windows` job is green in all four scenarios. Linux, GTK and macOS pass. The Web job hit the 30-minute limit during the Playwright download. The branch changes no web file.
- The trigger is a timing change, likely from the extra messages of FW-016. This is not confirmed.
- Review by a Codex child: no findings. The child did not run Windows tests.
- Checks: `zig build test` and all `build-win32-*` steps with `-Dtarget=x86_64-windows` pass. No Windows run yet.
- 2026-12-01: Merged into `trunk`. `zig build test` and the Win32 cross builds pass after the merge.

## Follow-ups

- Rerun the Web job on the branch or on `trunk` to confirm the Playwright download problem is only CI.
