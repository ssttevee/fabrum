// Browser tests of the web platform: Chromium, Firefox and WebKit, with
// Playwright (installed by setup.mjs into .tools/web-test).
//
//   node test/web/web_test.mjs <web_dir>      (zig build test-web)
//
// <web_dir> is `zig-out/web`. A small static server serves it under the path
// prefix /a/b/, on a free port, so every test also checks that the app works
// under a prefix. FABRUM_WEB_ENGINES=chromium,firefox,webkit chooses engines.
//
// The apps draw into canvases, so a test reads what the app did from the
// console: the services example logs a line `svc <what happened>` for each
// answer. A test finds a drawn button by its pixels (a white box).
import assert from "node:assert/strict";
import { createReadStream, existsSync, statSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import { after, before, describe, test } from "node:test";
import { pathToFileURL } from "node:url";

const webDir = path.resolve(process.argv[2] ?? "zig-out/web");
const toolDir = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../../.tools/web-test");
process.env.PLAYWRIGHT_BROWSERS_PATH ??= path.join(toolDir, "browsers");
if (!existsSync(path.join(toolDir, "node_modules", "playwright"))) {
  console.error("Playwright is not installed. Run: node test/web/setup.mjs");
  process.exit(1);
}
const playwright = await import(pathToFileURL(path.join(toolDir, "node_modules", "playwright", "index.mjs")));

const PREFIX = "/a/b/";
const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".wasm": "application/wasm",
  ".webmanifest": "application/manifest+json",
  ".png": "image/png",
};

/** A static server for `webDir` under PREFIX. `offline` makes it drop every connection. */
function createServer() {
  const state = { offline: false, requests: [] };
  const server = http.createServer((req, res) => {
    if (state.offline) {
      req.socket.destroy();
      return;
    }
    const url = new URL(req.url, "http://localhost");
    state.requests.push(url.pathname);
    if (!url.pathname.startsWith(PREFIX)) {
      res.writeHead(404).end("not found");
      return;
    }
    let file = path.join(webDir, decodeURIComponent(url.pathname.slice(PREFIX.length)));
    if (!file.startsWith(webDir)) {
      res.writeHead(403).end();
      return;
    }
    if (existsSync(file) && statSync(file).isDirectory()) file = path.join(file, "index.html");
    if (!existsSync(file)) {
      res.writeHead(404).end("not found");
      return;
    }
    res.writeHead(200, { "content-type": MIME[path.extname(file)] ?? "application/octet-stream", "cache-control": "no-cache" });
    createReadStream(file).pipe(res);
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      state.port = server.address().port;
      state.origin = `http://127.0.0.1:${state.port}`;
      state.close = () => {
        server.closeAllConnections();
        return new Promise((r) => server.close(r));
      };
      resolve(state);
    });
  });
}

const engines = (process.env.FABRUM_WEB_ENGINES ?? "chromium,firefox,webkit").split(",").map((s) => s.trim()).filter(Boolean);
const server = await createServer();
after(() => server.close());
const url = (p) => `${server.origin}${PREFIX}${p}`;

/** Opens an example. Returns the page and the `svc` lines it logs. */
async function open(context, example, { drawn = true } = {}) {
  const page = await context.newPage();
  const logs = [];
  const errors = [];
  page.on("console", (m) => {
    const text = m.text();
    if (text.startsWith("svc ")) logs.push(text.slice(4));
    else if (m.type() === "error") errors.push(text);
  });
  page.on("pageerror", (e) => errors.push(String(e)));
  await page.goto(url(`${example}/`));
  if (!drawn) {
    // an example of DOM controls: the first frame has run when the host has its controls
    await page.waitForFunction(() => (document.getElementById("app").fabrum?.framesRun ?? 0) > 0);
    return { page, logs, errors };
  }
  await page.waitForSelector("#app canvas");
  await page.waitForFunction(() => document.querySelector("#app canvas").width > 0);
  // the first frame has drawn when something is not transparent
  await page.waitForFunction(() => {
    const c = document.querySelector("#app canvas");
    const d = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    for (let i = 3; i < d.length; i += 4) if (d[i] !== 0) return true;
    return false;
  });
  return { page, logs, errors };
}

/** Waits until an async check is true (a page function that returns a promise is not awaited by waitForFunction). */
async function until(check, timeout = 15000) {
  const start = Date.now();
  while (!(await check())) {
    if (Date.now() - start > timeout) assert.fail(`timed out waiting for ${check}`);
    await new Promise((r) => setTimeout(r, 50));
  }
}

/** The next log line that matches, after the lines that were there. */
async function logged(logs, pattern, from = 0, timeout = 5000) {
  const start = Date.now();
  for (;;) {
    const hit = logs.slice(from).find((l) => pattern.test(l));
    if (hit !== undefined) return hit;
    if (Date.now() - start > timeout) assert.fail(`no log line like ${pattern}; got ${JSON.stringify(logs)}`);
    await new Promise((r) => setTimeout(r, 25));
  }
}

/**
 * The drawn white boxes of the first canvas (buttons and fields), sorted by
 * row and column, as [x, y, width, height] in CSS pixels. The light theme
 * draws controls in white on a light gray window.
 */
async function boxes(page) {
  return page.evaluate(() => {
    const c = document.querySelector("#app canvas");
    const dpr = c.width / c.getBoundingClientRect().width;
    const { width, height } = c;
    const d = c.getContext("2d").getImageData(0, 0, width, height).data;
    const white = (i) => d[i * 4] >= 249 && d[i * 4 + 1] >= 249 && d[i * 4 + 2] >= 249 && d[i * 4 + 3] === 255;
    const seen = new Uint8Array(width * height);
    const found = [];
    for (let start = 0; start < width * height; start++) {
      if (seen[start] || !white(start)) continue;
      let [x0, y0, x1, y1, n] = [width, height, 0, 0, 0];
      const stack = [start];
      seen[start] = 1;
      while (stack.length) {
        const i = stack.pop();
        const x = i % width;
        const y = (i - x) / width;
        n++;
        if (x < x0) x0 = x;
        if (x > x1) x1 = x;
        if (y < y0) y0 = y;
        if (y > y1) y1 = y;
        for (const j of [i - 1, i + 1, i - width, i + width]) {
          if (j < 0 || j >= width * height || seen[j] || !white(j)) continue;
          if ((j === i - 1 && x === 0) || (j === i + 1 && x === width - 1)) continue;
          seen[j] = 1;
          stack.push(j);
        }
      }
      if (n > 400) found.push([x0 / dpr, y0 / dpr, (x1 - x0 + 1) / dpr, (y1 - y0 + 1) / dpr]);
    }
    // rows first (boxes within 10 pixels of height are one row), then columns
    found.sort((a, b) => (Math.abs(a[1] - b[1]) < 10 ? a[0] - b[0] : a[1] - b[1]));
    return found;
  });
}

/** Whether the first visible <select> of the form is disabled. */
const select_disabled = (app) => app.locator("select >> visible=true").first().evaluate((el) => el.disabled);

/** The services example's controls, in the order that it draws them. */
const BUTTONS = ["copy", "paste", "message", "confirm", "menu", "edit", "file", "folder", "push", "alert", "draft"];

async function control(page, name) {
  // a hovered button is shaded, not white: take the pointer away and let the frame draw
  await page.mouse.move(795, 595);
  await page.waitForTimeout(100);
  const all = await boxes(page);
  assert.equal(all.length, BUTTONS.length, `found ${all.length} boxes: ${JSON.stringify(all)}`);
  const [x, y, w, h] = all[BUTTONS.indexOf(name)];
  return { x: x + w / 2, y: y + h / 2 };
}

async function press(page, name) {
  const { x, y } = await control(page, name);
  await page.mouse.click(x, y);
}

for (const engine of engines) {
  describe(`${engine}`, { concurrency: false }, () => {
    let browser;
    before(async () => {
      browser = await playwright[engine].launch();
    });
    after(async () => {
      await browser?.close();
    });

    const newContext = (options = {}) =>
      browser.newContext({ viewport: { width: 800, height: 600 }, colorScheme: "light", ...options });

    test("the counter loads under a path prefix and counts clicks", async () => {
      const context = await newContext();
      const { page, errors } = await open(context, "counter");
      assert.equal(new URL(page.url()).pathname, `${PREFIX}counter/`);
      // the buttons are DOM elements; the count is drawn into the canvas
      const plus = page.getByRole("button", { name: "+" });
      const minus = page.getByRole("button", { name: "\u2212" });
      await plus.waitFor();
      // the canvas as pixels; `changed` counts the pixels that differ from the snapshot
      const take = () => page.evaluate(() => {
        const c = document.querySelector("#app canvas");
        window.__snap = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      });
      const changed = () => page.evaluate(() => {
        const c = document.querySelector("#app canvas");
        const now = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
        let n = 0;
        for (let i = 0; i < now.length; i += 4) if (now[i] !== window.__snap[i] || now[i + 1] !== window.__snap[i + 1] || now[i + 2] !== window.__snap[i + 2] || now[i + 3] !== window.__snap[i + 3]) n++;
        return n;
      });
      await page.waitForTimeout(200);
      await take();
      await plus.click();
      await page.waitForTimeout(200);
      assert.ok((await changed()) > 100, "the count changed the picture");
      await minus.click();
      await page.waitForTimeout(200);
      assert.ok((await changed()) < 30, "minus brought back the first picture");
      assert.deepEqual(errors, []);
      await context.close();
    });

    test("keyboard: Tab focuses the first button, Space and Enter press buttons", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      // the first Tab enters the page element and focuses the first drawn button (Copy)
      await page.keyboard.press("Tab");
      await page.keyboard.press("Space");
      await logged(logs, /^copied$/);
      // two more Tabs reach Message; Enter presses it, and Escape answers its dialog
      await page.keyboard.press("Tab");
      await page.keyboard.press("Tab");
      await page.keyboard.press("Enter");
      const dialog = page.locator("dialog.fabrum-dialog[open]");
      await dialog.waitFor();
      await page.keyboard.press("Escape");
      await page.waitForSelector("dialog.fabrum-dialog", { state: "detached" });
      // after the dialog the drawn focus is where it was: Enter presses Message again
      await page.keyboard.press("Enter");
      await dialog.waitFor();
      await context.close();
    });

    test("typing into a drawn field and the copy key", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const field = await control(page, "draft");
      await page.mouse.click(field.x, field.y);
      await page.keyboard.type("hello");
      await page.keyboard.press("ControlOrMeta+A");
      await page.keyboard.press("ControlOrMeta+C");
      await page.keyboard.press("End");
      await page.keyboard.press("ControlOrMeta+V");
      // the field has the text twice if the paste worked, or once if the browser refused it
      await page.waitForTimeout(300);
      await press(page, "copy");
      await logged(logs, /^copied$/);
      const mark = logs.length;
      await press(page, "paste");
      const text = await logged(logs, /^text=/, mark);
      assert.match(text, /^text=hello(hello)?$/);
      await context.close();
    });

    test("clipboard: Copy then Paste", async () => {
      const options = engine === "chromium" ? { permissions: ["clipboard-read", "clipboard-write"] } : {};
      const context = await newContext(options);
      const { page, logs } = await open(context, "services");
      const field = await control(page, "draft");
      await page.mouse.click(field.x, field.y);
      await page.keyboard.type("clip");
      await press(page, "copy");
      await logged(logs, /^copied$/);
      if (engine === "chromium") {
        assert.equal(await page.evaluate(() => navigator.clipboard.readText()), "clip", "the system clipboard has the text");
      }
      // Firefox and WebKit refuse a script's read without a paste prompt that a headless run cannot answer:
      // the reply is then the app's own last copy, so the app still has paste
      const mark = logs.length;
      await press(page, "paste");
      assert.equal(await logged(logs, /^text=/, mark), "text=clip");
      await context.close();
    });

    test("a message dialog opens, takes focus, and closes", async () => {
      const context = await newContext();
      const { page } = await open(context, "services");
      await press(page, "message");
      const dialog = page.locator("dialog.fabrum-dialog[open]");
      await dialog.waitFor();
      assert.match(await dialog.innerText(), /Your settings were saved/);
      await dialog.getByRole("button", { name: "OK" }).click();
      await page.waitForSelector("dialog.fabrum-dialog", { state: "detached" });
      await context.close();
    });

    test("a question: a button, the default with Enter, and Escape", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const dialog = page.locator("dialog.fabrum-dialog[open]");

      await press(page, "confirm");
      await dialog.waitFor();
      await dialog.getByRole("button", { name: "Remove" }).click();
      await logged(logs, /^answer=0$/);

      let mark = logs.length;
      await press(page, "confirm");
      await dialog.waitFor();
      await page.keyboard.press("Enter");
      await logged(logs, /^answer=1$/, mark);

      mark = logs.length;
      await press(page, "confirm");
      await dialog.waitFor();
      await page.keyboard.press("Escape");
      await logged(logs, /^answer=null$/, mark);
      await page.waitForSelector("dialog.fabrum-dialog", { state: "detached" });
      await context.close();
    });

    test("a popup menu: keys, a submenu and Escape", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const menu = page.locator(".fabrum-menu");

      await press(page, "menu");
      await menu.waitFor();
      assert.equal(await menu.getByRole("menuitem").count(), 4);
      // Open is first; Remove is disabled and skipped
      await page.keyboard.press("ArrowDown");
      await page.keyboard.press("Enter");
      await logged(logs, /^answer=2$/);

      let mark = logs.length;
      await press(page, "menu");
      await menu.waitFor();
      await page.keyboard.press("ArrowDown");
      await page.keyboard.press("ArrowDown");
      await page.keyboard.press("ArrowRight");
      await menu.getByRole("menuitem", { name: "Details" }).waitFor();
      await page.keyboard.press("Enter");
      await logged(logs, /^answer=4$/, mark);

      mark = logs.length;
      await press(page, "menu");
      await menu.waitFor();
      await page.keyboard.press("Escape");
      await logged(logs, /^answer=null$/, mark);
      await menu.waitFor({ state: "detached" });

      // a press outside dismisses it too
      mark = logs.length;
      await press(page, "menu");
      await menu.waitFor();
      await page.mouse.click(700, 500);
      await logged(logs, /^answer=null$/, mark);

      // a disabled item does nothing; a click on an item chooses it
      mark = logs.length;
      await press(page, "menu");
      await menu.getByRole("menuitem", { name: "Remove" }).click({ force: true });
      assert.ok(await menu.isVisible(), "the disabled item left the menu open");
      await menu.getByRole("menuitem", { name: "Open" }).click();
      await logged(logs, /^answer=1$/, mark);
      await context.close();
    });

    test("system text entry in a dialog", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const dialog = page.locator("dialog.fabrum-dialog[open]");
      await press(page, "edit");
      await dialog.waitFor();
      const input = dialog.locator("input");
      assert.equal(await input.inputValue(), "Ada");
      await page.keyboard.type("Grace");
      await page.keyboard.press("Enter");
      await logged(logs, /^text=Grace$/);

      const mark = logs.length;
      await press(page, "edit");
      await dialog.waitFor();
      await dialog.getByRole("button", { name: "Cancel" }).click();
      await logged(logs, /^text=null$/, mark);
      await context.close();
    });

    test("a file chooser gives the name and the bytes", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const choose = async (file) => {
        const [chooser] = await Promise.all([page.waitForEvent("filechooser"), press(page, "file")]);
        await chooser.setFiles(file);
      };
      await choose({ name: "data.txt", mimeType: "text/plain", buffer: Buffer.from([1, 2, 3, 250]) });
      assert.equal(await logged(logs, /^file=/), "file=data.txt size=4 sum=256");

      let mark = logs.length;
      await choose({ name: "empty.txt", mimeType: "text/plain", buffer: Buffer.alloc(0) });
      assert.equal(await logged(logs, /^file=/, mark), "file=empty.txt size=0 sum=0");

      // a chooser with no file chosen is a cancel
      mark = logs.length;
      await choose([]);
      assert.equal(await logged(logs, /^file=/, mark), "file=null");
      await context.close();
    });

    test("a declared alert is a dialog that answers with a button", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const dialog = page.locator("dialog.fabrum-dialog[open]");
      await press(page, "alert");
      await dialog.waitFor();
      assert.match(await dialog.innerText(), /The settings change at once/);
      await dialog.getByRole("button", { name: "Apply" }).click();
      await logged(logs, /^alert=0$/);
      await page.waitForSelector("dialog.fabrum-dialog", { state: "detached" });

      // Escape answers with the button named Cancel
      const mark = logs.length;
      await press(page, "alert");
      await dialog.waitFor();
      await page.keyboard.press("Escape");
      await logged(logs, /^alert=1$/, mark);
      await context.close();
    });

    test("a directory chooser is not available", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      await press(page, "folder");
      await logged(logs, /^directory=unsupported$/);
      await context.close();
    });

    test("history: push, back and forward", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      await press(page, "push");
      await logged(logs, /^pushed \?page=1$/);
      assert.equal(new URL(page.url()).pathname + new URL(page.url()).search, `${PREFIX}services/?page=1`);
      await press(page, "push");
      await logged(logs, /^pushed \?page=2$/);
      assert.equal(new URL(page.url()).search, "?page=2");

      let mark = logs.length;
      await page.goBack();
      assert.equal(await logged(logs, /^moved /, mark), "moved ?page=1");
      mark = logs.length;
      await page.goBack();
      assert.equal(await logged(logs, /^moved /, mark), "moved ");
      assert.equal(new URL(page.url()).pathname, `${PREFIX}services/`);
      mark = logs.length;
      await page.goForward();
      assert.equal(await logged(logs, /^moved /, mark), "moved ?page=1");
      await context.close();
    });

    test("a page with unsaved text asks before it unloads", async () => {
      const context = await newContext();
      const { page, logs } = await open(context, "services");
      const unload = () => page.evaluate(() => window.dispatchEvent(new Event("beforeunload", { cancelable: true })));
      assert.equal(await unload(), true, "nothing to lose: the page may unload");
      const field = await control(page, "draft");
      await page.mouse.click(field.x, field.y);
      await page.keyboard.type("x");
      // the frame that follows the typing tells the guard: slow engines need more than a moment
      await until(async () => (await unload()) === false);
      await logged(logs, /^closing$/);
      await context.close();
    });

    test("form: DOM controls under the prefix take typing, clicks and choices", async () => {
      const context = await newContext();
      const { page, errors } = await open(context, "form", { drawn: false });
      const app = page.locator("#app");
      // the page keeps hidden probe elements for measure: only visible ones are controls
      const name = app.locator('input[type="text"] >> visible=true').first();
      await name.fill("Ada");
      assert.equal(await name.inputValue(), "Ada");
      await name.pressSequentially(" Lovelace");
      assert.equal(await name.inputValue(), "Ada Lovelace", "the model's echo keeps the text and the caret");
      const box = app.locator('input[type="checkbox"] >> visible=true').first();
      const was = await box.isChecked();
      await box.click();
      await page.waitForTimeout(100);
      assert.equal(await box.isChecked(), !was);
      // the form's model disables the other controls while this box is clear: set it again
      assert.equal(await select_disabled(app), !was ? false : true);
      await box.click();
      await page.waitForTimeout(100);
      assert.equal(await box.isChecked(), was);
      const select = app.locator("select >> visible=true").first();
      await select.selectOption({ index: 1 });
      assert.equal(await select.evaluate((el) => el.selectedIndex), 1);
      assert.ok((await app.locator("button >> visible=true").count()) > 0, "buttons are <button> elements");
      assert.deepEqual(errors, []);
      await context.close();
    });

    test("long list: the scroll view scrolls with the wheel", async () => {
      const context = await newContext();
      const { page, errors } = await open(context, "long_list", { drawn: false });
      const scroller = () => page.evaluate(() => {
        const el = [...document.querySelectorAll("#app *")].find((e) => e.scrollHeight > e.clientHeight + 50 && getComputedStyle(e).overflowY !== "visible");
        return el ? { top: el.scrollTop, height: el.scrollHeight, view: el.clientHeight } : null;
      });
      await page.waitForFunction(() => [...document.querySelectorAll("#app *")].some((e) => e.scrollHeight > e.clientHeight + 50 && getComputedStyle(e).overflowY !== "visible"));
      // the list sticks to the bottom (`stick_to_bottom`): wait for the end, then scroll up from it
      await page.waitForFunction(() => {
        const el = [...document.querySelectorAll("#app *")].find((e) => e.scrollHeight > e.clientHeight + 50 && getComputedStyle(e).overflowY !== "visible");
        return !!el && el.scrollTop + el.clientHeight >= el.scrollHeight - 5;
      });
      const first = await scroller();
      assert.ok(first, "a scroll view with more content than it shows");
      await page.mouse.move(400, 300);
      await page.mouse.wheel(0, -300);
      await page.waitForTimeout(300);
      const second = await scroller();
      assert.ok(second.top < first.top - 100, `scrolled up: ${first.top} then ${second.top}`);
      assert.deepEqual(errors, []);
      await context.close();
    });

    test("fetch: an async import loads a file, fails with 404, and cancels", async () => {
      const context = await newContext();
      const { page, logs, errors } = await open(context, "fetch", { drawn: false });
      const press = (name) => page.getByRole("button", { name }).click();
      await press("Fetch data");
      assert.equal(await logged(logs, /^ok /), "ok title=Notes from the server items=3");
      // the server answers 404 for a missing file: the import fails with its message
      await press("Fetch missing");
      assert.equal(await logged(logs, /^failed /), "failed HTTP 404");
      // a slow fetch is canceled before it ends: nothing arrives afterwards
      const from = logs.length;
      await press("Fetch slowly");
      await logged(logs, /^loading data.json\?delay=1500$/, from);
      await press("Cancel");
      await logged(logs, /^canceled$/, from);
      await page.waitForTimeout(2200);
      assert.deepEqual(logs.slice(from), ["loading data.json?delay=1500", "canceled"], "a canceled fetch posts nothing");
      // a slow fetch that is not canceled ends
      await press("Fetch slowly");
      await logged(logs, /^ok /, from);
      // the app's own import: the page posts a message to the handler that the app registered
      await page.evaluate(() => window.dispatchEvent(new Event("offline")));
      await logged(logs, /^network offline$/);
      await page.evaluate(() => window.dispatchEvent(new Event("online")));
      await logged(logs, /^network online$/);
      // the data file is cached for offline use
      await until(() => page.evaluate(async () => !!(await navigator.serviceWorker.ready).active));
      const keys = await page.evaluate(async () => (await (await caches.open((await caches.keys())[0])).keys()).map((r) => new URL(r.url).pathname));
      assert.ok(keys.includes("/a/b/fetch/data.json") && keys.includes("/a/b/fetch/tasks.js"), `cached: ${keys}`);
      // the browser logs the 404 itself
      assert.deepEqual(errors.filter((e) => !/404/.test(e)), []);
      await context.close();
    });

    test("stream: 1,000 items arrive in order with back pressure, and cancel stops them", async () => {
      const context = await newContext();
      const { page, logs, errors } = await open(context, "stream", { drawn: false });
      const press = (name) => page.getByRole("button", { name }).click();
      await press("Burst");
      assert.equal(await logged(logs, /^end /, 0, 15000), "end count=1000 in_order=true");
      const items = logs.filter((l) => l.startsWith("item "));
      assert.equal(items.length, 1000);
      assert.deepEqual(items.map((l) => l.slice(5)), Array.from({ length: 1000 }, (_, i) => `line ${i}`));
      // a slow stream is canceled after some items: nothing arrives afterwards
      const from = logs.length;
      await press("Start");
      await logged(logs, /^item line 2$/, from);
      await press("Stop");
      const stopped = await logged(logs, /^canceled after /, from);
      await page.waitForTimeout(500);
      assert.equal(logs.slice(from).at(-1), stopped, "a canceled stream posts nothing");
      // a stream that is not canceled ends
      const again = logs.length;
      await press("Start");
      assert.equal(await logged(logs, /^end /, again, 8000), "end count=20 in_order=true");
      assert.deepEqual(errors, []);
      await context.close();
    });

    test("the manifest, the icons and the service worker are served under the prefix", async () => {
      const context = await newContext();
      const page = await context.newPage();
      for (const example of ["counter", "form", "long_list", "transcript", "services", "fetch", "stream"]) {
        await page.goto(url(`${example}/`));
        const manifestUrl = await page.evaluate(() => document.querySelector('link[rel="manifest"]').href);
        assert.equal(manifestUrl, url(`${example}/manifest.webmanifest`));
        const manifest = await (await page.request.get(manifestUrl)).json();
        assert.equal(new URL(manifest.start_url, manifestUrl).pathname, `${PREFIX}${example}/`);
        assert.equal(new URL(manifest.scope, manifestUrl).pathname, `${PREFIX}${example}/`);
        assert.equal(manifest.display, "standalone");
        for (const icon of manifest.icons) {
          const res = await page.request.get(new URL(icon.src, manifestUrl).href);
          assert.equal(res.status(), 200);
          assert.equal(res.headers()["content-type"], "image/png");
        }
        const sw = await page.request.get(url(`${example}/sw.js`));
        assert.match(sw.headers()["content-type"], /javascript/);
        assert.match(await sw.text(), /const VERSION = "[0-9a-f]{16}"/);
      }
      await context.close();
    });

    test("offline: the app reloads from the cache, and a new worker drops old caches", async () => {
      const context = await newContext();
      const { page, errors } = await open(context, "counter");
      // the worker installs, takes control, and has cached the files
      await until(() => page.evaluate(async () => !!(await navigator.serviceWorker.ready).active && !!navigator.serviceWorker.controller));
      const names = await page.evaluate(() => caches.keys());
      assert.equal(names.length, 1);
      assert.match(names[0], /^fabrum:\/a\/b\/counter\/:[0-9a-f]{16}$/);
      const keys = await page.evaluate(async () => (await (await caches.open((await caches.keys())[0])).keys()).map((r) => new URL(r.url).pathname));
      for (const file of ["/a/b/counter/", "/a/b/counter/index.html", "/a/b/counter/counter.wasm", "/a/b/counter/fabrum.js", "/a/b/counter/services.js", "/a/b/counter/manifest.webmanifest"]) {
        assert.ok(keys.includes(file), `${file} is cached; got ${keys}`);
      }

      server.offline = true;
      try {
        await page.reload();
        await page.waitForSelector("#app canvas");
        await page.getByRole("button", { name: "+" }).waitFor();
        // a page under a query string (the app's history) also loads
        await page.goto(url("counter/?page=3"));
        await page.waitForSelector("#app canvas");
      } finally {
        server.offline = false;
      }

      // an old cache of this scope goes away when a worker activates; another scope's stays
      await page.evaluate(async () => {
        await caches.open("fabrum:/a/b/counter/:oldversion");
        await caches.open("fabrum:/a/b/other/:keep");
        for (const r of await navigator.serviceWorker.getRegistrations()) await r.unregister();
      });
      // leave the page, so that the registration has no client and can go; then a new worker installs
      await page.goto("about:blank");
      await page.goto(url("counter/"));
      await until(() => page.evaluate(async () => (await caches.keys()).length === 2 && !!navigator.serviceWorker.controller));
      const after = (await page.evaluate(() => caches.keys())).sort();
      assert.ok(!after.includes("fabrum:/a/b/counter/:oldversion"), `the old cache is gone: ${after}`);
      assert.ok(after.includes("fabrum:/a/b/other/:keep"), "another scope's cache stays");
      assert.deepEqual(errors, []);
      await context.close();
    });

    if (engine === "chromium") {
      test("Chromium finds the counter installable", async () => {
        const context = await newContext();
        const page = await context.newPage();
        await page.goto(url("counter/"));
        await until(() => page.evaluate(async () => !!(await navigator.serviceWorker.ready).active && !!navigator.serviceWorker.controller));
        const cdp = await context.newCDPSession(page);
        // the check reads the manifest and the worker again
        await page.reload();
        await page.waitForTimeout(500);
        const { installabilityErrors } = await cdp.send("Page.getInstallabilityErrors");
        assert.deepEqual(installabilityErrors, []);
        await context.close();
      });
    }
  });
}
