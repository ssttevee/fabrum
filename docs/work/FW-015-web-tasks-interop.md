# FW-015: Web tasks and app JS imports

- **Status:** Planned
- **Depends on:** FW-003
- **Branch:** `fw/015-web-tasks-interop`

## Goal

Give web apps async work and their own JS functions, as input for networking and storage packages.

## Scope

- A `Task` back end on the web: an async import whose result is posted as a message; cancellation.
- A way for an app to add its own JS imports to the same wasm module and to call back into it.
- An example that fetches a URL with `fetch` and shows the result.
- Document it in `docs/platforms.md` and `docs/guides/concurrency.md`.

## Acceptance criteria

- The example works in the three Playwright engines.
- Harness tests for the task back end.

## Log

- 2026-12-01: Planned.

## Follow-ups

- A portable HTTP and WebSocket package (question Q5).
