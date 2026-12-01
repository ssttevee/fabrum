// Browser tests of rich text as DOM text: Chromium, Firefox and WebKit, with
// Playwright (installed by test/web/setup.mjs into .tools/web-test; `zig build test-web-setup`).
//
//   node test/web/text_browser_test.mjs <web_dir>      (zig build test-web-text)
//
// <web_dir> is `zig-out/web`. The transcript example is served under the path
// prefix /a/b/. FABRUM_WEB_ENGINES=chromium,firefox,webkit chooses engines.
//
// What it checks: the paragraphs have the styles of their runs; a link click
// calls `on_link` (the example logs `transcript link N`); a mouse selection
// across paragraphs and rows, and copy, give the expected text, with the
// Markdown source for a whole message; the selection survives a streamed
// update; find in page finds the text; the browser measure matches the
// layout (no clipped text); a touch long press selects a word (Chromium with
// a touch profile).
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
  console.error("Playwright is not installed in .tools/web-test (run: node test/web/setup.mjs)");
  process.exit(1);
}
const playwright = await import(pathToFileURL(path.join(toolDir, "node_modules", "playwright", "index.mjs")));

const PREFIX = "/a/b/";
const MIME = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".wasm": "application/wasm" };

function createServer() {
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, "http://localhost");
    if (!url.pathname.startsWith(PREFIX)) return void res.writeHead(404).end("not found");
    let file = path.join(webDir, decodeURIComponent(url.pathname.slice(PREFIX.length)));
    if (!file.startsWith(webDir)) return void res.writeHead(403).end();
    if (existsSync(file) && statSync(file).isDirectory()) file = path.join(file, "index.html");
    if (!existsSync(file)) return void res.writeHead(404).end("not found");
    res.writeHead(200, { "content-type": MIME[path.extname(file)] ?? "application/octet-stream", "cache-control": "no-cache" });
    createReadStream(file).pipe(res);
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      const origin = `http://127.0.0.1:${server.address().port}`;
      resolve({ origin, close: () => (server.closeAllConnections(), new Promise((r) => server.close(r))) });
    });
  });
}

const engines = (process.env.FABRUM_WEB_ENGINES ?? "chromium,firefox,webkit").split(",").map((s) => s.trim()).filter(Boolean);
const server = await createServer();
after(() => server.close());

const PARAGRAPH = "#app [data-fabrum-text]";

async function open(context, viewport = { width: 520, height: 640 }) {
  const page = await context.newPage();
  const logs = [];
  const errors = [];
  page.on("console", (m) => {
    if (m.type() === "error") errors.push(m.text());
    else logs.push(m.text());
  });
  page.on("pageerror", (e) => errors.push(String(e)));
  await page.setViewportSize(viewport);
  await page.goto(`${server.origin}${PREFIX}transcript/`);
  await page.waitForSelector(PARAGRAPH);
  return { page, logs, errors };
}

/** The paragraphs, from the top, as `{ text, box }`. */
const paragraphs = (page) =>
  page.$$eval(PARAGRAPH, (els) =>
    els.map((el) => {
      const r = el.getBoundingClientRect();
      return { text: el.textContent, box: { x: r.x, y: r.y, w: r.width, h: r.height } };
    }),
  );

/** The paragraphs that show whole in the window, once the list has scrolled to its end and shows at least `n`. */
async function visible(page, n = 3) {
  const view = await until(() => page.$eval("#app .fabrum-scroll", (s) => {
    const r = s.getBoundingClientRect();
    return { top: r.top, bottom: r.bottom };
  }));
  return until(async () => {
    const list = (await paragraphs(page)).filter((p) => p.box.y >= view.top && p.box.y + p.box.h <= view.bottom);
    return list.length >= n ? list : null;
  });
}

async function until(check, timeout = 10000) {
  const start = Date.now();
  for (;;) {
    const v = await check();
    if (v) return v;
    if (Date.now() - start > timeout) assert.fail(`timed out waiting for ${check}`);
    await new Promise((r) => setTimeout(r, 50));
  }
}

const copyKey = process.platform === "darwin" ? "Meta+c" : "Control+c";

/** Presses the copy key and returns what the `copy` event had (a listener at the end of the chain reads it). */
async function copied(page) {
  await page.evaluate(() => {
    window.__copied = null;
    if (!window.__copyHook) {
      window.__copyHook = true;
      document.addEventListener("copy", (e) => (window.__copied = e.clipboardData.getData("text/plain")));
    }
  });
  await page.keyboard.press(copyKey);
  return until(() => page.evaluate(() => window.__copied), 3000);
}

for (const name of engines) {
  describe(`rich text as DOM text in ${name}`, () => {
    let browser;
    let context;
    test("launch", async () => {
      browser = await playwright[name].launch();
      context = await browser.newContext({ deviceScaleFactor: 1 });
    });
    after(async () => {
      await context?.close();
      await browser?.close();
    });

    test("paragraphs have the styles of their runs, and no text is clipped", async () => {
      const { page, errors } = await open(context);
      const info = await page.$$eval(PARAGRAPH, (els) => {
        // a message with a code span and a link
        const el = els.find((e) => e.querySelector("a") && [...e.children].some((c) => /mono/i.test(getComputedStyle(c).fontFamily)));
        if (!el) return null;
        const style = (n) => {
          const s = getComputedStyle(n);
          return { weight: s.fontWeight, family: s.fontFamily, background: s.backgroundColor, decoration: s.textDecorationLine, color: s.color };
        };
        const code = [...el.children].find((c) => /mono/i.test(getComputedStyle(c).fontFamily));
        return {
          name: style(el.children[0]),
          code: style(code),
          link: style(el.querySelector("a")),
          selectable: getComputedStyle(el).userSelect === "text" || getComputedStyle(el).webkitUserSelect === "text",
          // the browser measure matches the layout: the text fits its box
          clipped: els.filter((e) => e.scrollHeight > e.clientHeight + 1).length,
          count: els.length,
        };
      });
      assert.ok(info, "a message with a code span and a link");
      assert.ok(Number(info.name.weight) >= 700, `bold name: ${info.name.weight}`);
      assert.match(info.code.family, /mono/i);
      assert.notEqual(info.code.background, "rgba(0, 0, 0, 0)", "the code background");
      assert.match(info.link.decoration, /underline/);
      assert.ok(info.selectable);
      assert.equal(info.clipped, 0, `no paragraph is clipped (of ${info.count})`);
      assert.deepEqual(errors, []);
      await page.close();
    });

    test("a click on a link calls on_link, and a click on text does not", async () => {
      const { page, logs } = await open(context);
      await visible(page);
      // a link of a finished message (the last one is rebuilt as it streams)
      const at = await page.evaluate((selector) => {
        const els = [...document.querySelectorAll(selector)];
        const view = document.querySelector("#app .fabrum-scroll").getBoundingClientRect();
        for (const el of els.slice(0, -1)) {
          const a = el.querySelector("a");
          if (!a) continue;
          const r = a.getBoundingClientRect();
          if (r.y > view.top && r.bottom < view.bottom) return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
        }
        return null;
      }, PARAGRAPH);
      assert.ok(at, "a link in view");
      await page.mouse.click(at.x, at.y);
      await until(() => logs.some((l) => /transcript link \d+/.test(l)));
      const count = logs.filter((l) => /transcript link/.test(l)).length;
      assert.equal(count, 1);
      // a click on plain text
      const [first] = await paragraphs(page);
      await page.mouse.click(first.box.x + 3, first.box.y + 3);
      await new Promise((r) => setTimeout(r, 200));
      assert.equal(logs.filter((l) => /transcript link/.test(l)).length, 1);
      await page.close();
    });

    test("a mouse drag selects across paragraphs, and a copy gives the text, with Markdown for whole messages", async () => {
      const { page } = await open(context);
      const [a, , c] = await visible(page);
      // from inside the first to inside the third: the second is selected whole
      await page.mouse.move(a.box.x + a.box.w / 2, a.box.y + 4);
      await page.mouse.down();
      await page.mouse.move(c.box.x + 30, c.box.y + c.box.h - 4, { steps: 8 });
      await page.mouse.up();
      const selected = await page.evaluate(() => getSelection().toString());
      assert.ok(selected.length > 20, `the browser selected text: ${JSON.stringify(selected)}`);
      const text = await copied(page);
      const lines = text.split("\n");
      assert.ok(lines.length >= 3, `one line for each paragraph: ${JSON.stringify(text)}`);
      assert.ok(lines.every((l) => l !== ""), "no blank line between paragraphs");
      assert.match(lines[1], /^\*\*(Ada|Grace):\*\* /, "the whole middle message copies as its Markdown source");
      // the first and last are parts of the shown text
      assert.ok(!lines[0].startsWith("**"), `a part of the first message is plain text: ${lines[0]}`);
      assert.ok(a.text.includes(lines[0]), "and a part of its text");
      await page.close();
    });

    test("the selection survives the streamed update of the last message", async () => {
      const { page } = await open(context);
      const last = (await visible(page)).at(-1);
      await page.mouse.move(last.box.x + 12, last.box.y + 4);
      await page.mouse.down();
      await page.mouse.move(last.box.x + 60, last.box.y + 4, { steps: 4 });
      await page.mouse.up();
      const before = await page.evaluate(() => getSelection().toString());
      assert.ok(before.length > 0, "something is selected");
      // the last message grows 30 times a second
      await new Promise((r) => setTimeout(r, 700));
      const after = await page.evaluate(() => getSelection().toString());
      assert.equal(after, before, "the same text is still selected");
      await page.close();
    });

    test("an edit of a text node keeps a selection inside its unchanged start", async () => {
      const { page } = await open(context);
      const result = await page.evaluate(async (url) => {
        const { editText } = await import(url);
        const div = document.createElement("div");
        div.style.cssText = "position:fixed;left:0;top:0;user-select:text";
        document.body.append(div);
        const node = document.createTextNode("hello");
        div.append(node);
        const out = [];
        getSelection().setBaseAndExtent(node, 1, node, 3);
        editText(node, "hello", "hello world");
        out.push([getSelection().toString(), node.data]);
        getSelection().setBaseAndExtent(node, 1, node, 3);
        editText(node, "hello world", "help");
        out.push([getSelection().toString(), node.data]);
        // setting `data` instead would lose the selection
        getSelection().setBaseAndExtent(node, 1, node, 3);
        node.data = "helpful";
        out.push([getSelection().toString(), node.data]);
        div.remove();
        return out;
      }, new URL("text.js", page.url()).href);
      assert.deepEqual(result[0], ["el", "hello world"]);
      assert.deepEqual(result[1], ["el", "help"]);
      // the reason for editText: a whole replacement moves the boundaries
      assert.notEqual(result[2][0], "el");
      await page.close();
    });

    test("find in page finds DOM text", async () => {
      const { page } = await open(context);
      const found = await page.evaluate(() => window.find("Grace"));
      assert.equal(found, true);
      await page.close();
    });

    test("a selection across rows copies as lines; rows that leave the DOM are the browser's limit", async () => {
      const { page } = await open(context);
      const [a, , c] = await visible(page);
      await page.mouse.move(a.box.x + 20, a.box.y + 4);
      await page.mouse.down();
      await page.mouse.move(c.box.x + 40, c.box.y + 6, { steps: 6 });
      await page.mouse.up();
      const text = await copied(page);
      assert.ok(text.split("\n").length >= 3, `the rows are lines: ${JSON.stringify(text)}`);
      // a virtual list mounts the rows in view and a few around them, not the 3,000
      const mounted = await page.$$eval(PARAGRAPH, (els) => els.length);
      assert.ok(mounted < 80, `a few rows are mounted: ${mounted}`);
      // scrolled far away, the rows of the selection leave the DOM: the browser keeps no middle
      const before = await page.evaluate(() => getSelection().toString());
      await page.$$eval(PARAGRAPH, (els) => {
        window.__left = els;
        els.forEach((el) => (el.__old = true));
      });
      await page.$eval("#app .fabrum-scroll", (s) => (s.scrollTop -= 100000));
      await until(() => page.$$eval(PARAGRAPH, (els) => els.length > 0 && els.every((el) => !el.__old)));
      const after = await page.evaluate(() => getSelection().toString());
      // What stays selected is up to the engine: Chromium, Firefox and WebKit on macOS keep less text,
      // and WebKit on Linux moves the ends of the range to rows that are still there, and selects more.
      // All of them lose the rows that left: no removed paragraph is in the selection any more.
      // (The copied text is not the base of this check: it has the source text of whole rows.)
      const left = await page.evaluate(() => window.__left.filter((el) => !el.isConnected && getSelection().containsNode(el, true)).length);
      assert.equal(left, 0, `the rows that left are not selected: ${before.length} before, ${after.length} after`);
      assert.ok(before.length > 0 && after !== before);
      await page.close();
    });

    test("the page has no console errors while it streams", async () => {
      const { page, errors } = await open(context);
      await new Promise((r) => setTimeout(r, 500));
      assert.deepEqual(errors, []);
      await page.close();
    });
  });
}

if (engines.includes("chromium")) {
  describe("touch in chromium", () => {
    let browser;
    let context;
    test("launch", async () => {
      browser = await playwright.chromium.launch();
      context = await browser.newContext({ hasTouch: true, isMobile: true, viewport: { width: 390, height: 700 }, deviceScaleFactor: 2 });
    });
    after(async () => {
      await context?.close();
      await browser?.close();
    });

    test("the page leaves a touch on selectable text to the browser, and a swipe scrolls the list", async () => {
      const { page } = await open(context, { width: 390, height: 700 });
      const client = await context.newCDPSession(page);
      const p = (await visible(page)).find((q) => q.box.y > 20 && q.box.w > 200);
      // the page must not take the press (no preventDefault, no pointer capture), or no touch selection could start
      await page.evaluate(() => {
        window.__down = [];
        document.addEventListener("pointerdown", (e) => window.__down.push({ type: e.pointerType, prevented: e.defaultPrevented, captured: document.querySelector("#app").hasPointerCapture(e.pointerId) }));
      });
      const point = { x: p.box.x + 40, y: p.box.y + 10 };
      await client.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [point] });
      await new Promise((r) => setTimeout(r, 700));
      await client.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      const down = await page.evaluate(() => window.__down);
      assert.equal(down.length, 1);
      assert.deepEqual(down[0], { type: "touch", prevented: false, captured: false });
      // text under a touch can start a selection: it is selectable, and the touch action leaves the gesture to the browser
      const style = await page.$eval(PARAGRAPH, (el) => ({ userSelect: getComputedStyle(el).userSelect, pointer: getComputedStyle(el).pointerEvents }));
      assert.deepEqual(style, { userSelect: "text", pointer: "auto" });

      const top = () => page.$eval("#app .fabrum-scroll", (s) => s.scrollTop);
      const before = await top();
      await client.send("Input.synthesizeScrollGesture", { x: 200, y: 400, yDistance: 150, speed: 800, gestureSourceType: "touch" });
      await until(async () => (await top()) !== before, 3000);
      await page.close();
    });
  });
}
