# FW-017: Release 0.1

- **Status:** Planned
- **Depends on:** all other items
- **Branch:** `fw/017-release-0-1`

## Goal

Tag fabrum 0.1.0 with a change log and an up-to-date README.

## Scope

- `CHANGELOG.md` (Keep a Changelog format).
- `build.zig.zon` version 0.1.0.
- README: platform table, known gaps, web instructions, related packages.
- Tag `v0.1.0` locally; push only with approval.
- A manual pass of the web example in Safari.app (from FW-003).
- A real IME check on the web: the macOS Japanese IME in Chrome and in Safari.app, in a DOM text field (from FW-005).
- A manual Kotoeri (Japanese IME) check in a drawn text editor on AppKit, with the steps in `docs/platforms.md` (from FW-021).
- A real-device check of the `phone` web example on iOS Safari and Android Chrome: install, tap, type with an IME, the keyboard resize and the safe area (from FW-013).
- The VoiceOver checks of FW-014 (macOS window, list, Safari), with the steps in its work item log.

## Acceptance criteria

- CI is green on the tagged commit.
- The README has no stale status lines.

## Log

- 2026-12-01: Planned.

## Follow-ups

- None yet.
