// Browser tests of inline text entry on a touch device (FW-013): Chromium with
// the profile of a Pixel 7, and WebKit with the profile of an iPhone 15.
//
//   node test/web/touch_test.mjs <web_dir>      (zig build test-web-touch)
//
// The `phone` example has drawn text editors. A test taps one, and checks that
// the hidden text input (the mirror, `[data-fabrum-input]`) has the focus, that
// typing, a composition, Backspace and Enter reach the editor, that the
// selection goes both ways, that the safe area reaches the view, and that a
// `visualViewport` resize lays the app out again. The example logs `phone ...`
// lines, which the tests read from the console.
//
// An emulated browser shows no on-screen keyboard, and its composition is
// made of events. The tests prove the page side of the boundary. The manual
// checklist in docs/platforms.md covers a real keyboard.
// FABRUM_WEB_ENGINES=chromium,webkit chooses engines.
import assert from "node:assert/strict";
import { createReadStream, existsSync, statSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import { after, describe, test } from "node:test";
import { pathToFileURL } from "node:url";

const webDir = path.resolve(process.argv[2] ?? "zig-out/web");
const toolDir = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../../.tools/web-test");
process.env.PLAYWRIGHT_BROWSERS_PATH ??= path.join(toolDir, "browsers");
if (!existsSync(path.join(toolDir, "node_modules", "playwright"))) {
  console.error("Playwright is not installed. Run: node test/web/setup.mjs");
  process.exit(1);
}
const playwright = await import(pathToFileURL(path.join(toolDir, "node_modules", "playwright", "index.mjs")));

const MIME = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".wasm": "application/wasm", ".webmanifest": "application/manifest+json", ".png": "image/png" };
const server = http.createServer((req, res) => {
  const url = new URL(req.url, "http://localhost");
  let file = path.join(webDir, decodeURIComponent(url.pathname));
  if (!file.startsWith(webDir)) return res.writeHead(403).end();
  if (existsSync(file) && statSync(file).isDirectory()) file = path.join(file, "index.html");
  if (!existsSync(file)) return res.writeHead(404).end("not found");
  res.writeHead(200, { "content-type": MIME[path.extname(file)] ?? "application/octet-stream", "cache-control": "no-cache" });
  createReadStream(file).pipe(res);
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const origin = `http://127.0.0.1:${server.address().port}`;
after(() => {
  server.closeAllConnections();
  server.close();
});

// the profiles of the touch devices, each in its own engine
const PROFILES = { chromium: "Pixel 7", webkit: "iPhone 15" };
const engines = (process.env.FABRUM_WEB_ENGINES ?? "chromium,webkit").split(",").map((s) => s.trim()).filter((e) => PROFILES[e]);

/** A `visualViewport` that a test controls, for the on-screen keyboard. */
const FAKE_VISUAL_VIEWPORT = () => {
  const target = new EventTarget();
  const vv = Object.assign(target, { width: innerWidth, height: innerHeight, offsetTop: 0, offsetLeft: 0, scale: 1 });
  Object.defineProperty(window, "visualViewport", { value: vv, configurable: true });
  window.__setVisualViewport = (props) => {
    const before = vv.height;
    Object.assign(vv, props);
    vv.dispatchEvent(new Event("resize"));
    if (vv.height !== before) vv.dispatchEvent(new Event("scroll"));
  };
};

async function open(browser, engine) {
  const context = await browser.newContext({ ...playwright.devices[PROFILES[engine]] });
  const page = await context.newPage();
  await page.addInitScript(FAKE_VISUAL_VIEWPORT);
  const logs = [];
  const errors = [];
  page.on("console", (m) => {
    const text = m.text();
    if (text.startsWith("phone ")) logs.push(text.slice(6));
    // WebKit 27 (Linux) does not know the viewport key `interactive-widget`, and says so; the page keeps it for the browsers that do
    else if (m.type() === "error" && !/^Viewport argument key "interactive-widget" not recognized/.test(text)) errors.push(text);
  });
  page.on("pageerror", (e) => errors.push(String(e)));
  await page.goto(`${origin}/phone/`);
  await page.waitForFunction(() => (document.getElementById("app")?.fabrum?.framesRun ?? 0) > 0, null, { timeout: 20000 });
  return { context, page, logs, errors };
}

async function until(check, what, timeout = 10000) {
  const start = Date.now();
  while (!(await check())) {
    if (Date.now() - start > timeout) assert.fail(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 30));
  }
}

const mirror = (page) => page.evaluate(() => {
  const m = document.querySelector("[data-fabrum-input]");
  return m && { focused: document.activeElement === m, value: m.value, start: m.selectionStart, end: m.selectionEnd, direction: m.selectionDirection, top: m.getBoundingClientRect().top, height: m.getBoundingClientRect().height };
});
const lastLog = (logs, kind) => logs.filter((l) => l.startsWith(kind + " ")).at(-1)?.slice(kind.length + 1);

/** Taps the single-line editor, which is at the bottom of the window. */
async function tapLine(page) {
  const { width, height } = await page.evaluate(() => ({ width: innerWidth, height: document.getElementById("app").getBoundingClientRect().height }));
  await page.touchscreen.tap(width / 2, height - 24);
  await until(async () => (await mirror(page))?.focused, "the mirror to take the focus");
}

/** Fires what a browser fires for an input method that composes `steps` and commits the last. */
async function compose(page, steps) {
  await page.evaluate((steps) => {
    const m = document.querySelector("[data-fabrum-input]");
    const base = m.value;
    const from = m.selectionStart;
    const to = m.selectionEnd;
    m.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true, data: "" }));
    for (const step of steps) {
      m.value = base.slice(0, from) + step + base.slice(to);
      m.setSelectionRange(from + step.length, from + step.length);
      m.dispatchEvent(new CompositionEvent("compositionupdate", { bubbles: true, data: step }));
      m.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertCompositionText", data: step, isComposing: true }));
    }
    const last = steps.at(-1);
    m.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: last }));
    m.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: last, isComposing: false }));
  }, steps);
}

for (const engine of engines) {
  describe(`touch text entry in ${engine} (${PROFILES[engine]})`, { concurrency: false }, () => {
    let browser;
    let session;
    const get = async () => {
      browser ??= await playwright[engine].launch();
      return (session ??= await open(browser, engine));
    };
    after(async () => {
      await session?.context.close();
      await browser?.close();
    });

    test("a tap on a drawn editor gives the focus to the mirror, at the caret", async () => {
      const { page, errors } = await get();
      assert.equal(await mirror(page), null, "no mirror before an editor has focus");
      await tapLine(page);
      const m = await mirror(page);
      assert.equal(m.value, "");
      const field = await page.evaluate(() => document.getElementById("app").getBoundingClientRect().height);
      assert.ok(m.top > field / 2 && m.top < field, `the mirror is at the field, at ${m.top} of ${field}`);
      assert.deepEqual(errors, []);
    });

    test("typed text, Backspace and Enter reach the editor", async () => {
      const { page, logs } = await get();
      await page.keyboard.type("héllo");
      await until(() => lastLog(logs, "line") === "héllo", "the typed text");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "héll", "Backspace");
      assert.equal((await mirror(page)).value, "héll");
      await page.keyboard.press("Enter");
      await until(() => lastLog(logs, "sent") === "héll", "Enter to send");
      await until(async () => (await mirror(page)).value === "", "the mirror to follow the cleared editor");
      assert.ok((await mirror(page)).focused, "the keyboard stays");
    });

    test("a composition shows as a pre-edit and commits once", async () => {
      const { page, logs } = await get();
      const before = logs.length;
      await compose(page, ["n", "ni", "你"]);
      await until(() => lastLog(logs, "line") === "你", "the committed text");
      assert.equal(logs.slice(before).filter((l) => l.startsWith("line ")).length, 1, "one commit");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "", "Backspace over the composed text");
    });

    test("a real input method composition in Chromium (CDP) commits once", { skip: engine !== "chromium" }, async () => {
      const { page, logs, context } = await get();
      const cdp = await context.newCDPSession(page);
      const before = logs.length;
      await cdp.send("Input.imeSetComposition", { text: "ni", selectionStart: 2, selectionEnd: 2 });
      await cdp.send("Input.imeSetComposition", { text: "你", selectionStart: 1, selectionEnd: 1 });
      await cdp.send("Input.insertText", { text: "你" });
      await until(() => lastLog(logs, "line") === "你", "the committed text");
      assert.equal(logs.slice(before).filter((l) => l.startsWith("line ")).length, 1, "one commit");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "", "Backspace over the composed text");
    });

    test("the selection goes both ways", async () => {
      const { page, logs } = await get();
      await page.keyboard.type("abcdef");
      await until(() => lastLog(logs, "line") === "abcdef", "the text");
      // the mirror to the editor
      await page.evaluate(() => document.querySelector("[data-fabrum-input]").setSelectionRange(1, 4, "backward"));
      await until(async () => {
        const c = await page.evaluate(() => document.getElementById("app").fabrum.input.read());
        return c.anchor === 4 && c.head === 1;
      }, "the editor to take the selection of the mirror");
      // the editor to the mirror: an arrow key moves the caret, and the autocorrect replaces a word
      await page.keyboard.press("ArrowLeft");
      await until(async () => {
        const m = await mirror(page);
        return m.start === 1 && m.end === 1;
      }, "the mirror to follow the caret");
      await page.evaluate(() => {
        const m = document.querySelector("[data-fabrum-input]");
        m.setSelectionRange(0, 6);
        m.setRangeText("fixed", 0, 6, "end");
        m.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertReplacementText", data: "fixed" }));
      });
      await until(() => lastLog(logs, "line") === "fixed", "a replacement");
      assert.equal((await mirror(page)).value, "fixed");
    });

    test("another editor takes the mirror, and Escape takes it away", async () => {
      const { page, logs } = await get();
      // the notes editor is above the line editor
      const field = await page.evaluate(() => document.getElementById("app").getBoundingClientRect());
      const first = (await mirror(page)).top;
      await page.touchscreen.tap(field.width / 2, first - 40);
      await until(async () => (await mirror(page)).top < first - 20, "the mirror to move to the notes editor");
      assert.ok((await mirror(page)).focused, "the keyboard stays through the change");
      await page.keyboard.type("n");
      await until(() => lastLog(logs, "notes") === "n", "text in the notes editor");
      // a multi-line editor: Enter is a line break
      await page.keyboard.press("Enter");
      await page.keyboard.type("m");
      await until(() => lastLog(logs, "notes") === "n\nm", "a line break");
      await page.keyboard.press("Escape");
      await until(async () => (await mirror(page)) === null, "the mirror to go");
      assert.equal(await page.evaluate(() => document.activeElement === document.getElementById("app")), true, "the host has the keyboard again");
    });

    test("the safe area reaches the view", async () => {
      const { page, logs } = await get();
      await page.evaluate(() => {
        document.documentElement.style.setProperty("--fabrum-safe-top", "44px");
        document.documentElement.style.setProperty("--fabrum-safe-bottom", "34px");
        window.dispatchEvent(new Event("resize"));
      });
      await until(() => lastLog(logs, "safe") === "44 0 34 0", "the safe area in the view");
    });

    test("a smaller visual viewport lays the app out in it, and the editor stays in view", async () => {
      const { page, logs } = await get();
      await page.evaluate(() => {
        document.documentElement.style.removeProperty("--fabrum-safe-top");
        document.documentElement.style.removeProperty("--fabrum-safe-bottom");
        window.dispatchEvent(new Event("resize"));
      });
      await until(() => lastLog(logs, "safe") === "0 0 0 0", "the safe area back to zero");
      await tapLine(page);
      const full = await page.evaluate(() => innerHeight);
      await page.evaluate((h) => window.__setVisualViewport({ height: h }), full - 320);
      await until(() => page.evaluate((h) => document.getElementById("app").fabrum.height === h, full - 320), "the app to lay out in the visible part");
      await until(async () => {
        const m = await mirror(page);
        return m && m.top + m.height <= full - 320;
      }, "the mirror above the keyboard");
      // the keyboard goes
      await page.evaluate((h) => window.__setVisualViewport({ height: h }), full);
      await until(() => page.evaluate((h) => document.getElementById("app").fabrum.height === h, full), "the full height back");
    });
  });
}
