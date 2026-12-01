# FW-001: CI and a Linux container

- **Status:** Merged
- **Depends on:** none
- **Branch:** `fw/001-ci-linux-container`

## Goal

Run the tests of fabrum on Linux, macOS and Windows on each push, and run the GTK platform on Linux from this Mac.

## Scope

- Add `.github/workflows/ci.yml`: Linux (build, `zig build test`, GTK build, GTK tests under `xvfb-run`), macOS (build, `zig build test`), Windows (build, headless tests; desktop tests if the runner allows).
- Install Zig 0.17.0 from the official tarball in CI, with a cache.
- Add `tools/linux/Dockerfile` (GTK 4, Xvfb, Weston, ibus, AT-SPI tools, Zig 0.17.0 in the image) and `tools/linux/run.sh`, which runs a `zig build` command in the container with the repository mounted.
- Keep build output of the container in a cache directory under `.tools/` (ignored by git).
- Document CI and the container in `docs/platforms.md` or a new `docs/development.md`.

## Acceptance criteria

- `tools/linux/run.sh zig build test` passes on this Mac (aarch64 container).
- `tools/linux/run.sh zig build test -Dplatform=gtk` builds the GTK platform.
- The workflow file is valid (`actionlint` from a local install, or a careful review if it is not available).
- The CI run on GitHub is green after the first approved push (question Q3).

## Log

- 2026-12-01: Planned.
- 2026-12-01: A Codex design child gave a plan. Decisions: Ubuntu 24.04 image; manual Zig download with SHA-256 check (not `setup-zig`, which was not verified for 0.17.0); the Windows desktop tests go in a separate job with `continue-on-error`.
- 2026-12-01: Added `tools/linux/{Dockerfile,entry.sh,run.sh}`, `.github/workflows/ci.yml` and `docs/development.md`. The README links to the new page.
- 2026-12-01: Container results (aarch64, Docker Desktop):
  - `run.sh zig build test` passes (about 3.5 min with an empty cache; seconds when cached). Linux `native` is GTK, so this is the GTK build.
  - `run.sh zig build test -Dplatform=gtk` passes.
  - `--xvfb zig build test-windows` and `test-overlays` pass. Five repeats each: all pass.
  - `--weston` (headless) `test-windows` and `test-overlays` pass. Overlay transparent coverage is `yes` on Weston and `unavailable` on Xvfb.
  - `pyatspi`, `xdotool` and `ibus` run in the image.
- 2026-12-01: `zig build test` prints a line `failed command: ...test --listen=-` after some warnings, but the build summary says success and the exit code is 0. The cause is not known. It is noise from one test step, not a failure.
- 2026-12-01: `actionlint` 1.7.12 (in `.tools/`) reports no problem for `ci.yml`.
- 2026-12-01: The x86_64 image also builds (`docker build --platform linux/amd64`, emulated) and prints `zig 0.17.0`.
- 2026-12-01: Review by a Codex child. Two findings, both fixed:
  - The `windows-desktop` job missed `test-win32-rendering`, `-capture`, `-scrolling`, `-drawn-scroll` and `-services`. I added them.
  - `run.sh` shared one `passwd` file between runs. It now makes a unique file for each run and removes it on exit. The exit status of the command still passes through (tested with exit 7).
  - No finding was rejected.
- The Linux CI job runs the GTK desktop tests under Xvfb as required steps, because they passed 5 of 5 locally. The Windows desktop tests are not required, because nobody could run them before the first push.
- 2026-12-01: Merged into `trunk`. First CI run (46608495163): macOS and Windows pass. Linux fails: Zig rejects `-mfpmath=sse` in the x86_64 `gtk4.pc` (FW-008 fixes it). The Windows desktop job (not required) fails: `CreateDirectoryFailed` and a leak in the services test, and Direct2D canvas errors on the runner (FW-011 looks at them).
- 2026-12-01: CI run 46612479001 (after FW-011 and FW-007): macOS and Windows pass. Linux still fails on the `pkg-config` flags (FW-008). The Windows desktop job fails in the text and services tests (FW-020).
- 2026-12-01: CI run 46622354918: the first green run of all required jobs (Linux, Linux GTK input on X11, macOS, Windows). Only the Windows desktop job (not required) fails (FW-020).

## Follow-ups

- Web jobs come with FW-003 and FW-006.
- After the first CI runs, check the `windows-desktop` job. Move the steps that pass into the `windows` job.
- FW-008 uses `--xvfb` and `--weston` for X11 and Wayland checks. It can add AT-SPI and IME scripts in `tools/linux/`.
- Find the cause of the `failed command` line in the `zig build test` output.
