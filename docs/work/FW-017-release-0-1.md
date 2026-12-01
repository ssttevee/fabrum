# FW-017: Release 0.1

- **Status:** Blocked (no tag, by decision of the user)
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
- 2026-12-01: A Codex design child gave a plan. Decisions: one change log section for 0.1.0 with a list of breaking changes first; roadmap section 13 holds all follow-ups; the checklist links to `docs/platforms.md` for the long lists. I checked the breaking changes against `11c5bf5` (`max_breadth` was `usize = 256`; `Spec.rich_text`, `RenderCommand.rich_text`, `Surface.canvas2d` and the `Backend` entries are new). The child said the logs do not give a full API inventory: the list covers what I could confirm in the code.
- 2026-12-01: Wrote `CHANGELOG.md`, version `0.1.0` and the `CHANGELOG.md` package path in `build.zig.zon`, the README refresh, `docs/roadmap.md` (state, status of each section, section 13), `docs/release-checklist.md` (linked from `docs/development.md`). Fixed two rows of the status table in `docs/platforms.md`.
- 2026-12-01: Merged `trunk` (it added FW-024: the CI web job fails on Linux). FW-016 had not landed: the change log, the README and the checklist say that GTK and Win32 accessibility and the Orca and Narrator checks are not in 0.1.0 unless it is merged.
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). Two findings, both fixed: the roadmap status line said "ready to tag" while FW-024 and FW-016 were open; the change log showed `test-win32-*` as a command. No finding was rejected. The reviewer could not run `zig build -l`; the step names come from `build.zig`.
- 2026-12-01: `zig build test` passes (exit 0, with the known `failed command` line).

## Orchestrator to do

1. Merge FW-016 when it is ready. Then update `CHANGELOG.md` (the Accessibility part of Added), the README status and "Known gaps", `docs/roadmap.md` (section 2, section 9 and the accessibility gaps), and add the Orca and Narrator steps to `docs/release-checklist.md` section 7.
2. Merge FW-024 so that the CI `web` job is green.
3. Merge `trunk` again. Check that CI is green on the commit to tag.
4. Run the manual checks of `docs/release-checklist.md`, or accept the open ones.
5. Set the date in `CHANGELOG.md` (replace `Unreleased`). Tag `v0.1.0`. Push only with approval.
6. Check the "Known gaps" of `docs/platforms.md`: its parity table still shows "FW-005" in the Web column. This item did not rewrite that table.
- 2026-12-01: The preparation branch is merged into `trunk`. The orchestrator filled the web column of the parity tables in `docs/platforms.md`. Orchestrator answers: Canvas2D still draws no images (the encoder leaves them out), so the change log line is right. Q5 stays open in the roadmap. The tag waits for FW-016, FW-024, a green CI run and the user's choice about the manual checks.
- 2026-12-01: The user decided to leave fabrum untagged for now. The change log keeps "Unreleased". The tag, its date and its push wait for a later decision of the user.

## Follow-ups

- The parity tables of `docs/platforms.md` need a Web column with real values.
