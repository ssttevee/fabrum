# FW-022: Stream imports

- **Status:** Merged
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
- 2026-12-01: Started. A Codex child made the design plan. Decisions:
  - API: `Update.runStream`, `runStreamKey`, `Ui.taskStream`, `Update.streamSend`. The handler takes `app.StreamEvent` (`.item`, `.end`, `.failed`). There is no automatic dropped-count event.
  - An operation is a type with `name`, an optional native `run(stream: *app.Stream, arg)` and an optional `budget` (`app.StreamBudget`: items, bytes, input bytes).
  - Items are copied into message-owned memory (not the task arena), so a long stream does not grow its arena. The record counts queued items and bytes. `Message.release` frees the room.
  - Native: a task thread. `stream.emit` waits on a condition when the budget is full and wakes on cancel. `tryEmit` never waits. `takeInput` and `waitInput` read the bounded input queue.
  - Web: one callback contract in `tasks.js`: `streams[name](arg, { signal, emit, push, drained, onInput })`. `emit` answers `accepted`, `full`, `closed` or `too_large`. A full answer means the item is not queued. The core calls `stream_ready` when room appears. I chose not to support async iterators now. An adapter is small and can come later.
  - Send path: `ctx.streamSend(key, bytes)`, bounded and non-blocking (`WouldBlock`, `NotFound`, `Closed`, `Unsupported`).
  - Terminal events bypass the budget. A cancel marks the record, wakes waiters, and `processMessages` drops queued stream messages of a canceled record (this check already existed).
  - Shared files: a small `Core.tryEnqueue` in `runtime.zig`; two lines in `fabrum.js` (`env.streams`); everything else is in `tasks.js`, `interop.zig`, `task.zig`.
- 2026-12-01: Done: core, native back end, web back end, fake page (`streamItem`, `streamEnd`, `streamsSent`, `streamsReady`, `blockStreamSends`), example `stream.zig` and `stream_web.zig` with `web/stream.html`, docs (app, platforms, concurrency guide, examples, roadmap, networking).
- 2026-12-01: Tests: `src/app/stream_test.zig` (fake page: 1,000 items in order, cancel in the middle, end, failure, budget full, byte budget, send errors, key replacement, declared restart, refused start, shutdown; real thread: 1,000 items, cancel of a waiting thread, echo with `waitInput`, error after items, no `run`). `test/web/streams_test.mjs` (Node: example in a fake page, 1,000 items with back pressure, full and drained, cancel, failure, replace, send path and input limit). Browser test in `test/web/web_test.mjs` (1,000 items in order, stop, a full run). `zig build test`, `zig build test-web-node` and `zig build test-web` pass in Chromium, Firefox and WebKit on this Mac. Playwright browsers come from `~/Library/Caches/ms-playwright` through a symlink in `.tools/web-test/browsers`.
- 2026-12-01: Review by a Codex child. Findings and decisions:
  - Fixed (high): `Core.requeue` discarded messages while it held `queue_mutex`. A stream item takes its stream lock on discard, and a producer holds that lock while it waits for `queue_mutex`. Now the discard runs after the unlock.
  - Fixed (medium): the web input limit was a fixed 64 KiB and let a first big input pass. The page now gets `StreamBudget.input_bytes` in `stream_start` and refuses an input that does not fit.
  - Rejected (medium): a terminal event that fails to allocate is only logged. The stream cannot report that it ended without memory. A one-shot import drops its answer in the same case. The record is done, so the runtime reclaims it.
- 2026-12-01: Merged into `trunk`. All checks pass after the merge. Orchestrator answer for the `net` package: `options.overflow` with `.fail` and `.drop`; the default is `.fail`, so lost data is never silent.

## Follow-ups

- Async iterator adapter for web stream functions (`for await`), and a small `drop and count` helper for sources that can not pause.
- The `net` package (see `docs/networking.md`): WebSocket and server-sent events on `runStream`.
- `Stream.waitInput` has no timeout. A source that needs a keep-alive timer must use `takeInput` with `io.sleep`, or two threads.
- A stream that is replaced by key on native waits for the old thread to return (as tasks do). A source that blocks in non-cancelable I/O delays the replacement.
