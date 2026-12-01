# FW-015: Web tasks and app JS imports

- **Status:** Merged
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
- 2026-12-01: Plan from a Codex child (gpt-6.1-terra, high). Decisions:
  - A web page cannot suspend a task function on a promise. So `run` and `Ui.task` stay as they are and still fail on the web.
  - A new task kind, the async import, is the portable form: `Update.runImport`, `runImportKey` and `Ui.taskImport`.
  - An operation is a type with `name` and an optional native `run(task, arg) Reply`. With no back end, the runtime runs `Op.run` on a task thread. On the web, the page runs `tasks[name]`.
  - `Reply` is `.ok` bytes or `.failed` message. The caller decodes it.
  - Cancel on the web drops the answer and aborts an `AbortSignal` in a microtask. The record is done at once, without a reaper thread.
  - A web replacement can start before the old promise ends. This differs from native tasks and the docs say so.
  - The JS never runs inside a module call. Answers go through `fabrum.enter`.
  - `options.imports` adds import modules. A value may be a function that gets the `Fabrum` host. The `fabrum` name is reserved.
  - `fabrum_post` with `interop.onPost` lets JS post bytes to a `Handler([]const u8)`. A number has a generation.
- 2026-12-01: Built it.
  - Core: `src/app/task.zig` (`Reply`, `ImportBackend`, `ImportWrapper`, `Manager.startImport` and `completeImport`), `Runtime.Options.imports`, harness fake page (`Options.imports = .fake`, `importsStarted`, `importsCanceled`, `completeImport`, `refuseImports`).
  - Web: `web/interop.zig`, `web/tasks.js`, small edits in `web/fabrum.js` (`withBytes`, `post`, `mergeImports`, `dispose`).
  - Example `examples/fetch_web.zig` with page `examples/web/fetch.html` and `fetch/data.json`. It is in `build.zig` (a `data` field for files next to the page, cached by the service worker) and in the Pages index.
  - Docs: `platforms.md`, `app.md`, `guides/concurrency.md`, `guides/testing.md`, `examples.md`, `roadmap.md` (section 11), and the design `networking.md`.
  - Tests: `src/app/import_test.zig` (11 tests), `interop.zig` (post numbers), `test/web/tasks_test.mjs` (10 tests, in `test-web-node`), and a Playwright test in `web_test.mjs` (data, 404, cancel, own import, cache).
- 2026-12-01: Tests. `zig build test`, `test-web-node` and `test-web` pass (426 Zig tests; Firefox and WebKit, 18 browser tests each, `FABRUM_WEB_ENGINES=firefox,webkit`). Chromium was not run here (no `requestAnimationFrame` in headless Chromium on this Mac). CI runs it.
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). Fixed:
  - Post handlers outlived the runtime. `interop.detach` now clears them.
  - A declared or replaced import that the back end refused stayed pending. The record now ends with a `.failed` reply.
  - `withBytes` lost its source when `fabrum_alloc` grew the memory. It copies first and frees in `finally`.
  - Two task IDs could share a JS map key above 2^53. The key is now `hi:lo`.
  Also fixed (found by the test run): the guide snippet check needs each Zig block of a guide in `guide_snippets.zig`.
  Not fixed: none rejected.
- 2026-12-01: Merged into `trunk`. Checks after the merge pass (native, GTK, Node, Win32 cross build, Firefox and WebKit). Orchestrator answer: the stream import goes into core first (FW-022). Q5 (where the networking package lives) stays open for the app port.

## Follow-ups

- A portable HTTP and WebSocket package (question Q5). The design is in `docs/networking.md`.
- A stream import (`ctx.runStream`): many answers from one start, with the owner and cancel rules of tasks. A WebSocket needs it.
- Remove `interop.onPost` numbers when the owner component goes away (today the app calls `offPost`).
- A budget for queued posts per source, for back pressure on incoming streams.
- Chromium run of the new browser test in CI.
