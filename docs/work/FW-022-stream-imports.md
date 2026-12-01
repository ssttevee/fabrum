# FW-022: Stream imports

- **Status:** Planned
- **Depends on:** FW-015
- **Branch:** `fw/022-stream-imports`

## Goal

Let one start of async work give many results, so a WebSocket or a server-sent event stream maps to a stream of runtime messages on native and on the web.

## Scope

- A stream form of the import API from FW-015 (for example `Update.runStream`, `Ui.taskStream`): one start, many answers, an end, and an error. The same owner, key and cancel rules as `runImport`.
- Native back end: a task thread that posts each item. Web back end: the page calls a post function for each item and a done function at the end.
- Back pressure: a budget of queued items or bytes for each stream, with a documented behaviour when it is full (pause the source where the source can pause, or drop with a count).
- A send path into an open stream (a WebSocket send), or a documented pattern for it with a second import.
- An example that streams lines from a timer source on the web and on native.
- Tests: Zig tests with the fake page, a Node test, and a browser test.
- Update `docs/networking.md` to use it.

## Acceptance criteria

- One stream gives 1,000 items, and the app gets each one in order as a message (tests on native and on the web).
- Cancel stops the items, and no item arrives after the cancel.
- `zig build test`, `zig build test-web-node` and `zig build test-web` pass.

## Log

- 2026-12-01: Planned, from the FW-015 report. The FW-015 child and the orchestrator agree that the stream form belongs in core before a networking package starts.

## Follow-ups

- None yet.
