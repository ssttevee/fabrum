# FW-006: Web services, PWA and browser tests

- **Status:** Merged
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
- 2026-12-01: Design plan from a Codex child (gpt-6.1-terra, high). Decisions:
  - File replies: a new `app.platform.File` (`name`, `bytes`), `FileReply`, `message.postFile`, the
    service entry `openFileData` and `Update.openFileData`. `postFile` copies the name and the
    bytes into one block that the message owns, as `postText` does. `openFile` keeps its path
    reply, so native hosts do not change. On the web, `openFile` replies with the name only.
    AppKit, GTK and Win32 do not provide `openFileData`; recorded in the docs as a gap.
  - Replies wait in a table in the module (`services.Host`), with a request number that JS sends
    back (`fabrum_reply_index`, `_text`, `_file`). A number that is gone does nothing.
  - Requests go to JS as one import (`service(kind, id, ptr, len)`) with JSON, so the boundary
    stays small. JS code is in `services.js`; `fabrum.js` has the three imports and a few lines.
  - The beforeunload guard cannot wait for an async dialog: `preventDefault` when the app's guard
    holds, and the guard message runs. `close` tries `window.close()`.
  - The PWA files are made by a build tool (`build/web_pack.zig`, runs on the build machine)
    from templates. The version is a hash of the file names and contents. The worker uses
    `skipWaiting` and `clients.claim` (the app loads all files at start, so there is no mixed
    version). Icons are two checked-in PNGs, generated once with a script.
  - Tests use the Playwright library with `node:test`, not `@playwright/test`. One dependency.
- 2026-12-01: Implemented (commits `web: services, ...` to `docs: ...`).
  - Services: `message`, `confirm`, `menu`, `editText`, `openFile`, `openFileData`, clipboard,
    `close`, `cancelClose`, `quit` (nothing); `openDirectory` is not provided. Declared alerts
    (`app.dialogs.alert`) are `<dialog>` too (after the FW-005 merge; `wire.zig`, `controls.js`
    and `web.zig` have the `response` event). Declared menu items do nothing on the web.
  - A found problem, fixed: showing a dialog fires `blur` on the host synchronously, which
    called into the module while it was in the call that asked, and the page hung in a loop.
    Every request now runs in a microtask after the module's call returns, and every answer
    goes into the module from a microtask. A click is still in the same task, so the browser
    allows a file chooser and a clipboard write.
  - A found problem, fixed: Firefox of Playwright sends `cancel` before `change` for a chosen
    file. The page waits one second after `cancel` for a `change`.
  - Page URL: `app.platform.web.services.location`, `push`, `replace`, `onPopState`. The base is
    the page directory at start (`start(..., { base })`). A URL outside the base gives
    `error.OutsideBase`; the check is on the path prefix with a trailing slash.
  - PWA: `manifest.webmanifest`, `sw.js`, `pwa.js` and two icons for each example. `zig build web`
    installs them. The site is a `WriteFiles` directory in the build cache, installed into
    `zig-out/web` and served by the tests (so `--prefix` works). `zig-out/web/index.html` links to
    each example.
  - Examples: `examples/services_web.zig` (every service and the URL; it logs `svc ...` lines for
    the tests). The page templates of counter, form and long list got the manifest and the
    worker. Titles are in the `examples` list of `build.zig`.
  - Tests: `zig build test-web` (`test/web/web_test.mjs`, `setup.mjs`, a pinned Playwright 1.65.1
    with a lock file, installed into `.tools/web-test`). 17 checks in each engine, 52 in all
    (the Chromium run has one more): load under `/a/b/`, counter clicks, keyboard, typing and
    copy keys, clipboard, message, confirm, declared alert, menu, text entry, file chooser,
    directory (unsupported), history, unload guard, manifest and icons, form and long list
    controls, offline reload and old-cache deletion, installability (Chromium).
  - Zig test: `postFile` and `FileReply` in `runtime.zig` (a borrowed name and bytes, an empty
    file, a cancel; the testing allocator finds no leak).
  - CI: a `web` job in `ci.yml` (Node 22, Playwright with `--with-deps`, `zig build web`,
    `test-web-node`, `test-web`) and `.github/workflows/pages.yml` (build with `ReleaseSmall`,
    `upload-pages-artifact@v3`, `deploy-pages@v4` in a job with `pages: write` and
    `id-token: write`). `actionlint` is clean for both files. Pages is not enabled in the
    repository settings; the orchestrator does that.
  - Docs: `docs/platforms.md` (services on the web, the page URL, PWA template, GitHub Pages,
    the manual checklist for Android Chrome and iOS Safari, the tests), `docs/development.md`,
    `docs/guides/services.md`, README, and the table in `platform.zig`.
- 2026-12-01: Merged `trunk` (FW-005) into the branch. Conflicts were in `build.zig`, `web.zig` and
  `fabrum.js` (all additive). `zig build web` installs `controls.js` too. The form and long list
  examples are PWAs and have browser tests that reuse the FW-005 checks (typing and echo, the model
  disabling controls, a select, a wheel in the scroll view). Not copied: the IME and theme
  checks stay in `controls_test.mjs` and the manual list.
- 2026-12-01: Numbers (`-Doptimize=ReleaseSmall`, raw and gzip): counter 273,571 (97,716);
  form 353,018 (125,914); long list 276,043 (99,554); services 316,129 (112,332). The services code
  adds about 32 KB to the counter. `services.js` is 26 KB with comments.
  The browser tests take about 50 seconds for three engines on this Mac (after the install).
  The install is about 1.2 GB in `.tools/web-test`.
- 2026-12-01: Chrome on this Mac: Google Chrome 158 with a real profile (not a private window)
  reports no installability errors and fires `beforeinstallprompt` for the counter at
  `/a/b/counter/`. This meets the acceptance criterion. Playwright's own Chromium reports an
  empty list too (that check is in the tests).
- 2026-12-01: `zig build test` printed `failed command: .../test` once and exited 0. This is the
  known output of a test that writes `[default] (warn)` lines (see `docs/development.md`).
- 2026-12-01: Review by a Codex child (gpt-6.1-terra, high). Three findings, all fixed:
  - The worker served the app shell for a page at any deep path when offline. The shell's relative
    URLs break there. The fallback is removed: a worker cannot answer outside its scope, and a
    deep route cannot load relative files. The docs say to keep routes in the query string or
    fragment. (The first fix, a redirect for the address without a slash, did not work: that
    address is outside the scope. A test showed it.)
  - A request that threw in `dispatch` left its reply in the table, so the app waited for ever.
    The page now answers with a cancel (null) for a request that fails.
  - `closeApproved` stayed true when `window.close()` was refused, so the guard did not ask on a
    later close. It resets after 0.5 second.
  No finding was rejected. The re-run of the browser tests: 52 checks pass in the three engines.
- 2026-12-01: Merged `trunk` again (FW-012, FW-019, FW-021). Conflicts in `build.zig`, `web.zig`,
  `controls.js`, `wire.zig`. The `link` event of FW-012 kept number 9; the alert `response` event is
  now 10. `rich_text` and the declared alert both have a wire record. The transcript example is a
  PWA (page template, `text.js` in the shared files) and is in the Pages index and the manifest
  test. One Playwright install serves both suites: `test-web` runs `web_test.mjs` and
  `text_browser_test.mjs` (29 checks) after `setup.mjs`; `test-web-text` runs the text suite alone
  (it installs Playwright too, and now reads the site directory in the build cache). The CI `web`
  job runs `test-web`, so it runs both. Results: `zig build test` ok, `test-web-node` 16 + 10
  checks ok, `test-web` 52 + 29 checks ok.
- 2026-12-01: Merged into `trunk`. On this Mac, `test-web` passed in Firefox and WebKit (34 and 18 checks) but timed out in Chromium: headless Chromium fired no `requestAnimationFrame` at all, even on an empty page (the display likely slept). The CI web job on Linux covers Chromium. `FABRUM_WEB_ENGINES=firefox,webkit` limits the engines.
- 2026-12-01: GitHub Pages deploy run 46697287631 passed. `https://ssttevee.github.io/fabrum/` and the examples are live.

## Follow-ups

- GitHub Pages: the orchestrator enables Pages with the "GitHub Actions" source in the repository
  settings. After the first deploy, open `https://ssttevee.github.io/fabrum/` and install the app.
- Native `openFileData` for AppKit, GTK and Win32 (read the chosen path).
- Real devices: the checklist in `docs/platforms.md` (Android Chrome and iOS Safari) is not run.
  Safari.app and Firefox on this Mac were not driven by hand either.
- Safe-area insets for the layout (`env(safe-area-inset-*)`): the pages use `viewport-fit=cover`
  but the layout does not read the insets.
- Clipboard read in Firefox and Safari waits for the user's paste prompt; a page copy is
  returned only when the browser refuses. A `paste` event source could avoid the prompt for the
  paste key (the keydown is taken by the app, so the event does not fire now).
- Dialog queue: a new dialog replaces the open one (the old reply is null), as the drawn
  fallback does.
- Update flow: the worker takes control at once. A banner "a new version is ready" is not built.
