# FW-006: Web services, PWA and browser tests

- **Status:** Planned
- **Depends on:** FW-003
- **Branch:** `fw/006-web-services-pwa`

## Goal

Give the web platform its services, make the example an installable PWA under a path prefix, and test it in three browser engines.

## Scope

- Services: clipboard, alerts and confirmations (`<dialog>`), popup menus, file chooser (names and bytes), close request (`beforeunload`).
- The page URL and history (`pushState` under the path prefix) as a web service.
- PWA template: `manifest.webmanifest`, a service worker that caches the app files, relative URLs. `zig build web` installs it with the example.
- Playwright tests for Chromium, Firefox and WebKit, installed in `.tools/` (ignored by git), run by `zig build test-web`.
- A CI job for the web build and `test-web` (extends FW-001).
- A manual checklist for Android Chrome and iOS Safari in `docs/platforms.md`.
- Run `zig build test-web-node` in the CI web job (from FW-003).

## Acceptance criteria

- `zig build test-web` passes in all three engines: load under `/a/b/`, click, type, clipboard, a dialog, offline reload after the service worker installed.
- Chrome on this Mac offers to install the example.

## Log

- 2026-12-01: Planned.
- 2026-12-01: The orchestrator enabled GitHub Pages for the repository, with GitHub Actions as the source. The site URL is `https://ssttevee.github.io/fabrum/`.

## Follow-ups

- None yet.
