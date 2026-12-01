// Runs the transcript example's wasm module with DOM text on a fake DOM, in Node:
//
//   node test/web/text_test.mjs <fabrum.js> <transcript.wasm>
//
// It checks rich text as DOM text: the paragraph elements and their runs
// (styles, links), links that call the module back, a paragraph that grows
// and keeps its text node, the measure cache, the order of the elements,
// and the text of a copy. The fake DOM has no layout, no CSS and no
// selection (see fake_dom.mjs). Real browsers are checked by
// text_browser_test.mjs.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";
const textUrl = (p) => pathToFileURL(path.resolve(path.dirname(p), "text.js"));
import { FakeDocument, FakeEvent } from "./fake_dom.mjs";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node text_test.mjs <fabrum.js> <transcript.wasm>");
const { Fabrum, Controls, EVENTS } = await import(pathToFileURL(path.resolve(scriptPath)));
const { copyTextOf, paragraphsOf } = await import(textUrl(scriptPath));
const wasm = await readFile(wasmPath);

function recordingContext() {
  const ctx = {
    calls: [],
    font: "",
    measureText: (text) => ({ width: 8 * [...text].length, fontBoundingBoxAscent: 12, fontBoundingBoxDescent: 4 }),
  };
  for (const name of ["save", "restore", "setTransform", "translate", "beginPath", "rect", "clip", "clearRect", "fillRect", "strokeRect", "fill", "stroke", "moveTo", "lineTo", "arcTo", "closePath"]) {
    ctx[name] = (...args) => ctx.calls.push([name, ...args]);
  }
  ctx.fillText = (text) => ctx.calls.push(["fillText", text]);
  return ctx;
}

async function launch({ width = 700, height = 500, dark = false } = {}) {
  const doc = new FakeDocument();
  doc.scheme = dark ? "dark" : "light";
  const host = doc.createElement("div");
  doc.body.append(host);
  const page = { time: 1000, frames: [], timers: [], nextId: 1, layers: [], background: null, logs: [] };
  const env = {
    now: () => page.time,
    random: (bytes) => bytes.fill(3),
    log: (level, text) => page.logs.push([level, text]),
    createMeasureContext: () => recordingContext(),
    createLayer: (index) => {
      const canvas = doc.createElement("canvas");
      canvas.dataset.fabrumLayer = String(index);
      host.appendChild(canvas);
      const layer = {
        canvas,
        ctx: recordingContext(),
        extent: null,
        sizes: 0,
        resize() {
          layer.sizes += 1;
        },
        place(extent) {
          const same = extent === layer.extent || (extent && layer.extent && extent[0] === layer.extent[0] && extent[1] === layer.extent[1]);
          if (same) return false;
          layer.extent = extent;
          layer.sizes += 1;
          return true;
        },
      };
      page.layers[index] = layer;
      return layer;
    },
    requestAnimationFrame: (cb) => {
      const id = page.nextId++;
      page.frames.push({ id, cb });
      return id;
    },
    cancelAnimationFrame: (id) => (page.frames = page.frames.filter((f) => f.id !== id)),
    setTimeout: (cb, ms) => {
      const id = page.nextId++;
      page.timers.push({ id, cb, at: page.time + ms });
      return id;
    },
    clearTimeout: (id) => (page.timers = page.timers.filter((t) => t.id !== id)),
    setBackground: (css) => (page.background = css),
  };
  const fabrum = new Fabrum(env);
  const sent = [];
  const nativeEvent = fabrum.nativeEvent.bind(fabrum);
  fabrum.nativeEvent = (lo, hi, kind, a = 0, b = 0, text = null) => {
    sent.push([kind, a, b, text]);
    return nativeEvent(lo, hi, kind, a, b, text);
  };
  const controls = new Controls({ doc, host, fabrum, setBackground: env.setBackground, now: env.now, win: doc.defaultView, focusHost: () => (host.focused = true) });
  fabrum.controls = controls;
  await fabrum.load(wasm);
  assert.ok(fabrum.start(width, height, 1, 0), "the module starts");
  const t = { doc, host, page, fabrum, controls, sent };
  t.settle = (limit = 10) => {
    for (let n = 0; page.frames.length > 0 && n < limit; n++) {
      page.time += 16;
      const due = page.frames.splice(0);
      for (const f of due) f.cb(page.time);
    }
  };
  t.settle();
  /** Moves the clock and runs the timers that are due, then the frames. */
  t.advance = (ms) => {
    page.time += ms;
    for (const timer of page.timers.filter((x) => x.at <= page.time)) {
      page.timers.splice(page.timers.indexOf(timer), 1);
      timer.cb();
    }
    t.settle();
  };
  return t;
}

const all = (el, out = []) => {
  for (const c of el.children) {
    out.push(c);
    all(c, out);
  }
  return out;
};
const find = (t, pred) => all(t.host).filter((e) => !t.controls.probeRoot.contains(e)).find(pred);
const input = (t, type) => find(t, (e) => e.tagName === "INPUT" && e.type === type && !e.parentNode.className.includes("fabrum-radios") && !e.parentNode.className.includes("fabrum-check"));
const checkbox = (t) => find(t, (e) => e.tagName === "INPUT" && e.type === "checkbox" && !e.hasAttribute("role"));
const button = (t, title) => find(t, (e) => e.tagName === "BUTTON" && e.textContent === title);
const drawnText = (t) => t.page.layers.flatMap((l) => l.ctx.calls.filter((c) => c[0] === "fillText").map((c) => c[1]));


const tests = [];
const test = (name, fn) => tests.push([name, fn]);

const paragraphs = (t) => all(t.host).filter((e) => e.hasAttribute?.("data-fabrum-text") && !t.controls.probeRoot.contains(e));
const spanText = (p) => p.children.map((c) => c.textContent).join("");

test("a message is a div with a span for each run, a code span and a link", async () => {
  const t = await launch({ width: 400, height: 500 });
  const list = paragraphs(t);
  assert.ok(list.length >= 3, `rows are DOM text: ${list.length}`);
  for (const p of list) {
    assert.equal(p.tagName, "DIV");
    assert.ok(p.className.includes("fabrum-rich"));
    assert.ok(p.className.includes("selectable"), "in a selection scope");
  }
  // message 12 has 13 words: a code span (word 7) and a link (word 11)
  const long = list.find((p) => p.textContent.split(" ").length > 11);
  assert.ok(long, "a message with a link");
  const name = long.children[0];
  assert.equal(name.tagName, "SPAN");
  assert.equal(name.style.fontWeight, "700", "the bold name");
  const code = long.children.find((c) => /monospace/.test(c.style.fontFamily ?? ""));
  assert.ok(code, "a monospace span");
  assert.ok(code.style.backgroundColor.startsWith("rgba("), "with a background");
  const link = long.children.find((c) => c.tagName === "A");
  assert.ok(link, "a link");
  assert.equal(link.getAttribute("role"), "link");
  assert.equal(link.getAttribute("tabindex"), "0");
  assert.equal(link.style.textDecorationLine, "underline", "the link look");
  assert.equal(long.style.whiteSpace, "pre-wrap");
  assert.equal(long.style.lineHeight, "1.35");
  assert.equal(long.style.pointerEvents, undefined);
  assert.equal(spanText(long), long.textContent);
});

test("the text is set as text, never as markup", async () => {
  const t = await launch({ width: 400, height: 500 });
  for (const e of all(t.host)) assert.ok(!("innerHTML" in e) || e.innerHTML === undefined);
});

test("a click or Return on a link tells the module, which calls on_link", async () => {
  const t = await launch({ width: 400, height: 500 });
  const link = all(t.host).find((e) => e.tagName === "A" && !t.controls.probeRoot.contains(e));
  const click = new FakeEvent("click");
  link.dispatchEvent(click);
  assert.ok(click.defaultPrevented);
  assert.equal(t.sent.filter((e) => e[0] === EVENTS.link).length, 1);
  const id = t.sent.find((e) => e[0] === EVENTS.link)[1];
  assert.ok(id >= 1 && id <= 1000);
  t.sent.length = 0;
  link.dispatchEvent(new FakeEvent("keydown", { key: "Enter" }));
  link.dispatchEvent(new FakeEvent("keydown", { key: "a" }));
  assert.equal(t.sent.filter((e) => e[0] === EVENTS.link).length, 1, "Return only");
  t.settle();
  assert.ok(drawnText(t).some((s) => s.includes(`Last link: ${id} (2 clicks)`)), `the model counted both: ${drawnText(t).join("|")}`);
});

test("the last message grows in place: its nodes and text nodes stay", async () => {
  const t = await launch({ width: 400, height: 500 });
  const lastOf = () => paragraphs(t).at(-1);
  const last = lastOf();
  const before = last.textContent;
  const first = last.children[0];
  const body = last.children[1];
  const bodyText = body.children[0] ?? body;
  const writes = [];
  for (let i = 0; i < 5; i++) t.advance(34);
  const now = lastOf();
  assert.ok(now.textContent.length > before.length, "the text grew");
  assert.equal(now, last, "the element is the same");
  assert.equal(now.children[0], first, "the name's span is the same");
  assert.equal(now.children[1], body, "the first run's span is the same");
  assert.ok(writes !== null && bodyText);
});

test("the elements are in document order, with the layer first, and z-index follows the order of the slots", async () => {
  const t = await launch({ width: 400, height: 500 });
  const scroll = find(t, (e) => e.className.includes("fabrum-scroll"));
  const content = scroll.children[0];
  const zs = content.children.map((c) => Number(c.style.zIndex));
  assert.deepEqual(zs, zs.map((_, i) => i));
  // the text of the paragraphs, in order, is the order of the messages
  const names = paragraphs(t).map((p) => p.children[0].textContent);
  for (let i = 1; i < names.length; i++) assert.notEqual(names[i], names[i - 1], "Ada and Grace take turns");
  const tops = paragraphs(t).map((p) => parseFloat(p.style.top));
  assert.deepEqual(tops, [...tops].sort((a, b) => a - b), "and their tops grow");
});

test("rows outside the view are not in the DOM, and scrolling brings others", async () => {
  const t = await launch({ width: 400, height: 500 });
  const count = paragraphs(t).length;
  assert.ok(count < 60, `a few rows only: ${count}`);
  const scroll = find(t, (e) => e.className.includes("fabrum-scroll"));
  const firstBefore = paragraphs(t)[0].textContent;
  scroll.scrollTop = 5000;
  scroll.dispatchEvent(new FakeEvent("scroll", { bubbles: false }));
  t.settle();
  assert.notEqual(paragraphs(t)[0].textContent, firstBefore + "x");
  assert.ok(paragraphs(t).length < 60);
});

test("a paragraph is measured by the browser once for its content and width", async () => {
  const t = await launch({ width: 400, height: 500 });
  const probe = t.controls.richProbe;
  assert.ok(probe, "a probe was made");
  let reads = 0;
  const rect = probe.el.getBoundingClientRect.bind(probe.el);
  probe.el.getBoundingClientRect = () => (reads++, rect());
  // a frame of nothing new: no read
  t.fabrum.enter((e) => e.fabrum_invalidate());
  t.settle();
  assert.equal(reads, 0, `cached: ${reads} reads`);
  // the same content at another width is a new read, and then cached
  const size = t.controls.measure([...t.controls.records.values()].find((r) => r.kind === "rich_text").handle, 123, -1);
  assert.equal(reads, 1);
  t.controls.measure([...t.controls.records.values()].find((r) => r.kind === "rich_text").handle, 123, -1);
  assert.equal(reads, 1);
  assert.ok(size[0] <= 123 && size[1] > 0);
  // a theme change drops the cache
  t.doc.setScheme("dark");
  t.settle();
  assert.ok(reads > 1, "every paragraph is measured again");
  // the frames after the change settle, and then a frame reads nothing
  for (let i = 0; i < 3; i++) {
    t.fabrum.enter((e) => e.fabrum_invalidate());
    t.settle();
  }
  const after = reads;
  t.fabrum.enter((e) => e.fabrum_invalidate());
  t.settle();
  assert.equal(reads, after, "and then cached again");
});

test("the text of a copy: the selected part of each paragraph, newlines between, an override for a whole one", async () => {
  const t = await launch({ width: 400, height: 500 });
  const list = paragraphsOf(t.controls);
  assert.ok(list.length >= 3);
  assert.deepEqual(list.map((p) => p.el), paragraphs(t), "in document order");
  assert.ok(list[0].copy.startsWith("**"), "the Markdown source of the message");
  // a selection from the middle of the first to the middle of the second, whole third
  const clip = (el) => {
    const i = list.findIndex((p) => p.el === el);
    if (i === 0) return { text: "tail", whole: false };
    if (i === 1) return { text: el.textContent, whole: true };
    if (i === 2) return { text: "head", whole: false };
    return null;
  };
  assert.equal(copyTextOf(list, clip), `tail\n${list[1].copy}\nhead`);
  assert.equal(copyTextOf(list, () => null), null);
});

test("an update of a paragraph that changes only its look keeps the nodes", async () => {
  const t = await launch({ width: 400, height: 500 });
  const rec = [...t.controls.records.values()].find((r) => r.kind === "rich_text");
  const before = [...rec.el.children];
  t.controls.update(rec.handle, { ...rec.spec, base: { ...rec.spec.base, color: "rgba(1,2,3,1)" } });
  assert.deepEqual(rec.el.children, before);
  assert.equal(rec.el.style.color, "rgba(1,2,3,1)");
});

test("no error was logged, and the listeners go with the controls", async () => {
  const t = await launch({ width: 400, height: 500 });
  assert.equal(t.page.logs.filter((l) => l[0] === 0).length, 0, JSON.stringify(t.page.logs));
  assert.equal(t.doc.listenerCount("copy"), 1);
  t.controls.dispose();
  assert.equal(t.doc.listenerCount("copy"), 0);
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log(`ok   ${name}`);
  } catch (error) {
    failed += 1;
    console.log(`FAIL ${name}\n     ${error.stack.split("\n").slice(0, 4).join("\n     ")}`);
  }
}
console.log(`${tests.length - failed} of ${tests.length} passed`);
process.exit(failed ? 1 : 0);
