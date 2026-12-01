// Browser tests of inline text entry on a desktop profile (FW-023): Chromium,
// Firefox and WebKit, with a mouse and a physical keyboard.
//
//   node test/web/desktop_text_test.mjs <web_dir>      (zig build test-web-desktop)
//
// The `phone` example has drawn text editors. The page edits the focused one
// with a hidden text input (the mirror, `[data-fabrum-input]`) in every
// browser, so that drawn editors have an input method. The tests check that
// typed text, an input method composition, Tab, shortcuts, arrow keys and the
// mouse still work as they did without the mirror. The example logs `phone ...`
// lines, which the tests read from the console. In Chromium the composition
// comes from the DevTools protocol (`Input.imeSetComposition`); the other
// engines get the events that an input method fires.
// FABRUM_WEB_ENGINES=chromium,firefox,webkit chooses engines.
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

const engines = (process.env.FABRUM_WEB_ENGINES ?? "chromium,firefox,webkit").split(",").map((s) => s.trim()).filter(Boolean);
const VIEWPORT = { width: 800, height: 600 };

/** Opens the phone example. `options` is the source of the options of `start`. */
async function open(browser, options = "") {
  const context = await browser.newContext({ viewport: VIEWPORT });
  const page = await context.newPage();
  const logs = [];
  const errors = [];
  page.on("console", (m) => {
    const text = m.text();
    if (text.startsWith("phone ")) logs.push(text.slice(6));
    // WebKit 27 (Linux) does not know the viewport key `interactive-widget`, and says so; the page keeps it for the browsers that do
    else if (m.type() === "error" && !/^Viewport argument key "interactive-widget" not recognized/.test(text)) errors.push(text);
  });
  page.on("pageerror", (e) => errors.push(String(e)));
  if (options) {
    await page.route("**/phone/", async (route) => {
      const response = await route.fetch();
      const body = (await response.text()).replace('start("./phone.wasm", {', `start("./phone.wasm", { ${options},`);
      await route.fulfill({ response, body });
    });
  }
  await page.goto(`${origin}/phone/`);
  await page.waitForFunction(() => (document.getElementById("app")?.fabrum?.framesRun ?? 0) > 0, null, { timeout: 20000 });
  // two tab stops around the app, to see where Tab goes
  await page.evaluate(() => {
    const app = document.getElementById("app");
    for (const [id, where] of [["before", "beforebegin"], ["after", "afterend"]]) {
      // an input: Firefox on macOS does not Tab to a button
      const b = document.createElement("input");
      b.id = id;
      b.style.cssText = "position:fixed;left:0;width:1px;height:1px;opacity:0;" + (id === "before" ? "top:0" : "bottom:0");
      app.insertAdjacentElement(where, b);
    }
  });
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
  return m && { focused: document.activeElement === m, value: m.value, start: m.selectionStart, end: m.selectionEnd, direction: m.selectionDirection };
});
/** The focused drawn editor as the module has it. */
const client = (page) => page.evaluate(() => {
  const c = document.getElementById("app").fabrum.input.read();
  return c && { text: c.text, anchor: c.anchor, head: c.head, x: c.x, y: c.y, height: c.height };
});
const active = (page) => page.evaluate(() => document.activeElement?.id || document.activeElement?.tagName);
const lastLog = (logs, kind) => logs.filter((l) => l.startsWith(kind + " ")).at(-1)?.slice(kind.length + 1);
const COUNT = (logs, kind) => logs.filter((l) => l.startsWith(kind + " ")).length;

/** The single-line editor is at the bottom of the window. */
const lineAt = () => ({ x: VIEWPORT.width / 2, y: VIEWPORT.height - 24 });
async function clickLine(page) {
  const { x, y } = lineAt();
  await page.mouse.click(x, y);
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
  describe(`desktop text entry in ${engine}`, { concurrency: false }, () => {
    let browser;
    let session;
    const get = async () => {
      browser ??= await playwright[engine].launch();
      return (session ??= await open(browser));
    };
    after(async () => {
      await session?.context.close();
      await browser?.close();
    });

    test("a click on a drawn editor gives the focus to the mirror, which takes typed text", async () => {
      const { page, logs, errors } = await get();
      assert.equal(await mirror(page), null, "no mirror before an editor has focus");
      await clickLine(page);
      await page.keyboard.type("héllo wörld");
      await until(() => lastLog(logs, "line") === "héllo wörld", "the typed text");
      await until(async () => (await client(page)).text === "héllo wörld", "the module's text");
      assert.equal((await mirror(page)).value, "héllo wörld");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "héllo wörl", "Backspace");
      assert.deepEqual(errors, []);
    });

    test("arrow keys, Home, End and Shift move the drawn caret and selection", async () => {
      const { page } = await get();
      const length = Buffer.byteLength("héllo wörl");
      await page.keyboard.press("Home");
      await until(async () => (await client(page)).head === 0, "the caret at the start");
      assert.equal((await client(page)).anchor, 0);
      await page.keyboard.press("ArrowRight");
      await until(async () => (await client(page)).head === 1, "the caret after one character");
      await until(async () => (await mirror(page)).start === 1, "the mirror to follow the caret");
      await page.keyboard.press("Shift+ArrowRight");
      await page.keyboard.press("Shift+ArrowRight");
      // `é` is two bytes
      await until(async () => (await client(page)).head === 4 && (await client(page)).anchor === 1, "a selection with Shift");
      const m = await mirror(page);
      assert.deepEqual([m.start, m.end], [1, 3]);
      await page.keyboard.press("Shift+End");
      await until(async () => (await client(page)).head === length, "the selection to the end");
      await page.keyboard.press("End");
      await until(async () => {
        const c = await client(page);
        return c.anchor === length && c.head === length;
      }, "the caret at the end");
      await page.keyboard.press("ArrowLeft");
      await until(async () => (await client(page)).head === length - 1, "the caret one character back");
    });

    test("a shortcut reaches the module: select all, and undo", async () => {
      const { page, logs } = await get();
      await page.keyboard.press("ControlOrMeta+A");
      await until(async () => {
        const c = await client(page);
        return c.anchor === 0 && c.head === Buffer.byteLength(c.text);
      }, "the whole text selected");
      const m = await mirror(page);
      assert.deepEqual([m.start, m.end], [0, m.value.length]);
      // typing replaces the selection, then undo brings the text back
      await page.keyboard.type("x");
      await until(() => lastLog(logs, "line") === "x", "the replacement");
      await page.keyboard.press("ControlOrMeta+Z");
      await until(() => lastLog(logs, "line") === "héllo wörl", "undo");
      await until(async () => (await mirror(page)).value === "héllo wörl", "the mirror to follow the undo");
    });

    test("a mouse click places the caret and a drag selects, with the focus kept", async () => {
      const { page } = await get();
      const c = await client(page);
      const y = c.y + c.height / 2;
      // the field starts at the padding of the view
      const left = 12;
      // a click in the text: the caret goes there, not to the end
      await page.mouse.click(left + 2, y);
      await until(async () => {
        const n = await client(page);
        return n.head === 0 && n.anchor === 0;
      }, "the caret at the start by a click");
      assert.ok((await mirror(page)).focused, "the mirror keeps the focus");
      // a drag from the start to far right selects everything
      await page.mouse.move(left + 2, y);
      await page.mouse.down();
      await page.mouse.move(left + 100, y, { steps: 4 });
      await page.mouse.move(VIEWPORT.width - 20, y, { steps: 4 });
      await page.mouse.up();
      const length = Buffer.byteLength("héllo wörl");
      await until(async () => {
        const n = await client(page);
        return n.anchor === 0 && n.head === length;
      }, "the dragged selection");
      const m = await mirror(page);
      assert.ok(m.focused, "the mirror keeps the focus after the drag");
      assert.deepEqual([m.start, m.end], [0, "héllo wörl".length]);
    });

    test("a composition shows as a pre-edit and commits once", async () => {
      const { page, logs } = await get();
      await page.keyboard.press("End");
      const before = COUNT(logs, "line");
      await compose(page, ["n", "ni", "你"]);
      await until(() => lastLog(logs, "line") === "héllo wörl你", "the committed text");
      assert.equal(COUNT(logs, "line") - before, 1, "one commit");
      await until(async () => (await client(page)).text === "héllo wörl你", "the module's text");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "héllo wörl", "Backspace over the composed text");
    });

    test("a real input method composition in Chromium (CDP) commits once", { skip: engine !== "chromium" }, async () => {
      const { page, logs, context } = await get();
      const cdp = await context.newCDPSession(page);
      const before = COUNT(logs, "line");
      await cdp.send("Input.imeSetComposition", { text: "ni", selectionStart: 2, selectionEnd: 2 });
      await cdp.send("Input.imeSetComposition", { text: "你", selectionStart: 1, selectionEnd: 1 });
      await cdp.send("Input.insertText", { text: "你" });
      await until(() => lastLog(logs, "line") === "héllo wörl你", "the committed text");
      assert.equal(COUNT(logs, "line") - before, 1, "one commit");
      await page.keyboard.press("Backspace");
      await until(() => lastLog(logs, "line") === "héllo wörl", "Backspace over the composed text");
    });

    test("Enter in the single-line editor sends the text once", async () => {
      const { page, logs } = await get();
      await page.keyboard.press("Enter");
      await until(() => lastLog(logs, "sent") === "héllo wörl", "Enter to send");
      assert.equal(COUNT(logs, "sent"), 1);
      await until(async () => (await mirror(page)).value === "", "the mirror to follow the cleared editor");
    });

    test("Tab and Shift-Tab move the drawn focus and leave the page at the ends", async () => {
      const { page } = await get();
      await clickLine(page);
      await until(async () => await client(page), "the module's focused editor");
      const line = await client(page);
      // the line editor is the last element of the chain: Tab goes on in the page
      await page.keyboard.press("Tab");
      await until(async () => (await active(page)) === "after", "the focus in the page after the app");
      await page.waitForTimeout(150);
      assert.equal(await active(page), "after", "the focus does not come back");
      // Shift-Tab from the line editor goes to the notes editor
      await clickLine(page);
      await until(async () => await client(page), "the module's focused editor");
      await page.keyboard.press("Shift+Tab");
      await until(async () => {
        const c = await client(page);
        return c && c.y < line.y - 20;
      }, "the notes editor");
      assert.ok((await mirror(page)).focused, "the mirror keeps the focus");
      // the notes editor is the first: Shift-Tab goes on in the page, and does not come back
      await page.keyboard.press("Shift+Tab");
      await until(async () => (await active(page)) === "before", "the focus in the page before the app");
      await page.waitForTimeout(150);
      assert.equal(await active(page), "before", "the focus does not come back");
      // Tab from the notes editor goes to the line editor
      await page.mouse.click(VIEWPORT.width / 2, 480);
      await until(async () => (await mirror(page))?.focused && (await client(page))?.y < line.y - 20, "the notes editor by a click");
      await page.keyboard.press("Tab");
      await until(async () => (await client(page))?.y > line.y - 5, "Tab to the line editor");
      assert.ok((await mirror(page)).focused, "the mirror keeps the focus");
    });

    test("the focus can leave the mirror for the page, and the mirror does not take it back", async () => {
      const { page } = await get();
      await clickLine(page);
      await page.focus("#before");
      await page.waitForTimeout(150);
      assert.equal(await active(page), "before");
      await page.keyboard.type("zz");
      assert.equal(await page.inputValue("#before"), "zz");
      // a click on the editor takes the keyboard again
      await clickLine(page);
    });

    // the clipboard of the page needs a permission that Firefox and WebKit do not give to a test
    test("copy and paste work through the drawn editor", { skip: engine !== "chromium" }, async () => {
      const { page, logs, context } = await get();
      await context.grantPermissions(["clipboard-read", "clipboard-write"]);
      await clickLine(page);
      await page.keyboard.type("ab");
      await until(() => lastLog(logs, "line") === "ab", "the text");
      await page.keyboard.press("ControlOrMeta+A");
      await until(async () => (await client(page)).head === 2, "the selection");
      await page.keyboard.press("ControlOrMeta+C");
      await page.waitForTimeout(200);
      await page.keyboard.press("End");
      await until(async () => (await client(page)).anchor === 2, "the caret at the end");
      await page.keyboard.press("ControlOrMeta+V");
      await until(() => lastLog(logs, "line") === "abab", "the pasted text");
      await until(async () => (await mirror(page)).value === "abab", "the mirror to follow the paste");
      await page.keyboard.press("ControlOrMeta+A");
      await until(async () => (await client(page)).head === 4, "the selection");
      await page.keyboard.press("ControlOrMeta+X");
      await until(() => lastLog(logs, "line") === "", "the cut text");
      await page.keyboard.press("ControlOrMeta+V");
      await until(() => lastLog(logs, "line") === "abab", "the text pasted back");
      await page.keyboard.press("Escape");
      await until(async () => (await mirror(page)) === null, "the mirror to go");
    });

    test("Escape takes the mirror away", async () => {
      const { page, logs } = await get();
      await clickLine(page);
      await page.keyboard.press("ControlOrMeta+A");
      await page.keyboard.type("a");
      await until(() => lastLog(logs, "line") === "a", "text");
      await page.keyboard.press("Escape");
      await until(async () => (await mirror(page)) === null, "the mirror to go");
      assert.equal(await active(page), "app");
    });
  });

  describe(`desktop text entry without the mirror in ${engine}`, { concurrency: false }, () => {
    test("inlineText: false leaves the drawn editor to the host", async () => {
      const browser = await playwright[engine].launch();
      const { context, page, errors } = await open(browser, "inlineText: false");
      try {
        const { x, y } = lineAt();
        await page.mouse.click(x, y);
        await page.keyboard.type("abc");
        await page.waitForTimeout(200);
        assert.equal(await mirror(page), null, "no mirror");
        assert.equal(await page.evaluate(() => document.getElementById("app").fabrum.input), null);
        assert.deepEqual(errors, []);
      } finally {
        await context.close();
        await browser.close();
      }
    });
  });
}
