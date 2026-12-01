# FW-001: CI and a Linux container

- **Status:** Planned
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

## Follow-ups

- Web jobs come with FW-003 and FW-006.
