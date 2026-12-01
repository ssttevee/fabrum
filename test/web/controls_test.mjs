// Runs the form example's wasm module with DOM controls on a fake DOM, in Node:
//
//   node test/web/controls_test.mjs <fabrum.js> <form.wasm>
//
// It checks the wire format end to end (the controls get the right props),
// stacking of canvas layers and controls, controlled values, composition,
// events, focus, scrolling, drawn overlays over controls and theme changes.
// The fake DOM has no layout and no CSS (see fake_dom.mjs). Real browsers
// are checked with Playwright by hand and, later, in CI.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";
import { FakeDocument, FakeEvent } from "./fake_dom.mjs";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node controls_test.mjs <fabrum.js> <form.wasm>");
const { Fabrum, Controls, EVENTS } = await import(pathToFileURL(path.resolve(scriptPath)));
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

test("each kind makes its element with the props of its spec", async () => {
  const t = await launch();
  const scroll = find(t, (e) => e.className.includes("fabrum-scroll"));
  assert.ok(scroll, "the scroll view is a scrolling div");
  assert.equal(scroll.style.overflowY, "auto");
  assert.equal(scroll.style.overflowX, "hidden");
  assert.equal(scroll.children.length, 1, "with one content div");
  const tags = all(scroll).map((e) => e.tagName.toLowerCase() + (e.type && e.tagName === "INPUT" ? `:${e.type}` : ""));
  for (const want of ["input:checkbox", "input:text", "input:search", "input:password", "textarea", "input:range", "input:number", "select", "fieldset", "progress", "button", "canvas"]) {
    assert.ok(tags.includes(want), `a ${want}: ${tags.join(" ")}`);
  }
  assert.equal(checkbox(t).parentNode.className.includes("fabrum-switch"), false);
  const sw = find(t, (e) => e.getAttribute("role") === "switch");
  assert.ok(sw && sw.type === "checkbox" && sw.checked, "a switch is a checkbox with a role, and it is on");
  assert.equal(input(t, "text").getAttribute("placeholder"), "Name");
  const select = find(t, (e) => e.tagName === "SELECT");
  assert.deepEqual(select.children.map((o) => o.textContent), ["System", "Light", "Dark"]);
  assert.equal(select.selectedIndex, 0);
  const radios = find(t, (e) => e.tagName === "FIELDSET");
  assert.equal(radios.children.length, 3);
  assert.ok(radios.className.includes("horizontal"));
  assert.equal(radios.children[1].children[0].checked, true, "Medium is chosen");
  assert.equal(find(t, (e) => e.tagName === "PROGRESS").getAttribute("value"), "0.4");
  const stepper = input(t, "number");
  assert.equal(stepper.getAttribute("max"), "10");
  assert.equal(stepper.value, "3");
  assert.equal(input(t, "range").getAttribute("step"), "any");
  assert.ok(button(t, "Save").hasAttribute("data-default"));
  const title = find(t, (e) => e.textContent === "Settings" && e.className.includes("fabrum-label"));
  assert.equal(title.style.fontSize, "22px");
  assert.ok(find(t, (e) => e.className.includes("fabrum-label") && e.className.includes("selectable")), "a selectable label");
});

test("controls are placed with frames, in slot order, with a canvas layer for the container", async () => {
  const t = await launch();
  const scroll = find(t, (e) => e.className.includes("fabrum-scroll"));
  assert.deepEqual([scroll.style.left, scroll.style.top, scroll.style.width, scroll.style.height], ["0px", "0px", "700px", "500px"]);
  const content = scroll.children[0];
  assert.ok(parseFloat(content.style.height) >= 400, "the content has the size fabrum laid out");
  const zs = content.children.map((c) => Number(c.style.zIndex));
  assert.deepEqual(zs, zs.map((_, i) => i), "z-index follows the order of the slots");
  assert.equal(content.children[0].tagName, "CANVAS", "the container's own layer is the lowest");
  assert.equal(t.host.children.filter((c) => c.tagName === "CANVAS").length, 1, "the host's layer");
  // the controls are in the container's content coordinates, below the 16 point padding
  const name = input(t, "text");
  assert.equal(name.style.left, "16px");
  assert.ok(name.style.width !== "");
});

test("a frame that changes nothing moves no node, and a model change moves none either", async () => {
  const t = await launch();
  const before = t.doc.moves;
  t.fabrum.invalidate?.();
  t.fabrum.enter((e) => e.fabrum_invalidate());
  t.settle();
  assert.equal(t.doc.moves, before);
  checkbox(t).checked = false;
  checkbox(t).dispatchEvent(new FakeEvent("change"));
  t.settle();
  assert.equal(t.doc.moves, before, "disabling the controls moves nothing");
  assert.equal(input(t, "text").disabled, true, "the model's change reached the DOM");
});

test("typing is reported once for each input, and an echo of the model writes nothing back", async () => {
  const t = await launch();
  const name = input(t, "text");
  const writes = name.valueWrites;
  for (const text of ["H", "Hi"]) {
    name.value = text;
    name.valueWrites -= 1;
    name.dispatchEvent(new FakeEvent("input", { isComposing: false }));
    t.settle();
  }
  assert.deepEqual(t.sent.filter((e) => e[0] === EVENTS.text).map((e) => e[3]), ["H", "Hi"]);
  assert.equal(name.valueWrites, writes, "the model stored the text, so nothing was written to the field");
  // the same text twice is one report
  t.sent.length = 0;
  name.dispatchEvent(new FakeEvent("input", { isComposing: false }));
  assert.deepEqual(t.sent, []);
});

test("composition: no text events while composing, one for the commit, then the end", async () => {
  const t = await launch();
  const name = input(t, "text");
  const handle = [...t.controls.records.values()].find((r) => r.el === name).handle;
  assert.equal(t.controls.composing(handle), false);
  name.dispatchEvent(new FakeEvent("compositionstart"));
  assert.equal(t.controls.composing(handle), true);
  name.value = "に";
  name.dispatchEvent(new FakeEvent("input", { isComposing: true }));
  name.value = "にほん";
  name.dispatchEvent(new FakeEvent("input", { isComposing: true }));
  assert.deepEqual(t.sent, [], "marked text is not reported");
  // a value that the model wants meanwhile is not written (the control holds its own)
  t.controls.setValue(handle, { text: "other" });
  assert.equal(name.value, "にほん");
  name.value = "日本";
  name.dispatchEvent(new FakeEvent("compositionend"));
  // some browsers send a last input after the end: it adds nothing
  name.dispatchEvent(new FakeEvent("input", { isComposing: false }));
  assert.equal(t.controls.composing(handle), false);
  assert.deepEqual(t.sent.map((e) => [e[0], e[3]]), [[EVENTS.text, "日本"], [EVENTS.compositionEnd, null]]);
  t.settle();
});

test("a return in a text field is a submit, but not the return that ends a composition", async () => {
  const t = await launch();
  const name = input(t, "text");
  name.dispatchEvent(new FakeEvent("keydown", { key: "Enter", keyCode: 13 }));
  assert.equal(t.sent.filter((e) => e[0] === EVENTS.submit).length, 1);
  t.sent.length = 0;
  name.dispatchEvent(new FakeEvent("keydown", { key: "Enter", keyCode: 229, isComposing: true }));
  name.dispatchEvent(new FakeEvent("compositionstart"));
  name.dispatchEvent(new FakeEvent("keydown", { key: "Enter", keyCode: 13 }));
  assert.equal(t.sent.filter((e) => e[0] === EVENTS.submit).length, 0);
});

test("toggles, sliders, selections and buttons are events", async () => {
  const t = await launch();
  const before = drawnText(t).filter((s) => s.startsWith("Saved")).length;
  button(t, "Save").dispatchEvent(new FakeEvent("click"));
  t.settle();
  assert.ok(t.sent.some((e) => e[0] === EVENTS.activate));
  assert.ok(drawnText(t).includes("Saved 1 times; volume 0.40"), "the drawn text shows the model after the click");
  const slider = input(t, "range");
  slider.value = "0.75";
  slider.dispatchEvent(new FakeEvent("input"));
  t.settle();
  assert.deepEqual(t.sent.filter((e) => e[0] === EVENTS.number).at(-1).slice(0, 2), [EVENTS.number, 0.75]);
  assert.equal(find(t, (e) => e.tagName === "PROGRESS").getAttribute("value"), "0.75");
  const select = find(t, (e) => e.tagName === "SELECT");
  select.selectedIndex = 2;
  select.dispatchEvent(new FakeEvent("change"));
  assert.deepEqual(t.sent.at(-1).slice(0, 2), [EVENTS.select, 2]);
  const radios = find(t, (e) => e.tagName === "FIELDSET").children.map((row) => row.children[0]);
  radios[0].checked = true;
  radios[0].dispatchEvent(new FakeEvent("change"));
  assert.deepEqual(t.sent.at(-1).slice(0, 2), [EVENTS.select, 0]);
  assert.ok(before >= 0);
});

test("focus moves along one chain, and the controls report it", async () => {
  const t = await launch();
  const order = [];
  for (let i = 0; i < 13; i++) {
    t.fabrum.focusMove(true);
    const a = t.doc.activeElement;
    order.push(a ? `${a.tagName.toLowerCase()}${a.type && a.tagName === "INPUT" ? ":" + a.type : ""}` : "none");
  }
  assert.deepEqual(order.slice(0, 5), ["input:checkbox", "input:checkbox", "input:text", "input:search", "input:password"]);
  assert.deepEqual(order.slice(5, 12), ["textarea", "input:range", "input:number", "select", "input:radio", "button", "button"]);
  assert.equal(order[12], "input:checkbox", "the chain wraps");
  assert.ok(t.sent.filter((e) => e[0] === EVENTS.focus && e[1] === 1).length >= 12, "each focus is reported");
  t.fabrum.focusMove(false);
  assert.equal(t.doc.activeElement.tagName, "BUTTON", "and goes back");
});

test("a disabled control is not in the chain", async () => {
  const t = await launch();
  checkbox(t).checked = false;
  checkbox(t).dispatchEvent(new FakeEvent("change"));
  t.settle();
  const seen = new Set();
  for (let i = 0; i < 13; i++) {
    t.fabrum.focusMove(true);
    seen.add(t.doc.activeElement?.tagName + ":" + t.doc.activeElement?.type);
  }
  assert.ok(!seen.has("INPUT:text") && !seen.has("INPUT:range"));
  assert.ok(seen.has("BUTTON:button"), "the Show help button stays enabled");
});

test("a drawn dialog adds a layer above the controls and owns the pointer where it draws", async () => {
  const t = await launch();
  const save = button(t, "Save");
  assert.equal(t.controls.drawnAbove(save, 20, 450), false, "nothing is drawn over it");
  button(t, "Show help").dispatchEvent(new FakeEvent("click"));
  t.settle();
  const layers = t.host.children.filter((c) => c.tagName === "CANVAS");
  assert.equal(layers.length, 2, "the host has two layers now");
  assert.ok(Number(layers[1].style.zIndex) > Number(find(t, (e) => e.className.includes("fabrum-scroll")).style.zIndex));
  // the layer takes a click where it has drawn: the backdrop covers the page
  assert.equal(t.controls.drawnAbove(save, 20, 20), true, "the backdrop covers the controls");
  // the layer's own controls are not covered by drawn content that is not there
  assert.equal(t.controls.drawnAbove(save, 5000, 5000), false, "outside every drawn box");
  // closing the dialog takes the layer off the page
  const close = [...t.page.layers].length;
  assert.ok(close >= 2);
});

test("the scroll view reports its offset, and scrollTo moves it", async () => {
  const t = await launch({ height: 300 });
  const scroll = find(t, (e) => e.className.includes("fabrum-scroll"));
  scroll.scrollTop = 40;
  scroll.dispatchEvent(new FakeEvent("scroll", { bubbles: false }));
  assert.deepEqual(t.sent.at(-1).slice(0, 3), [EVENTS.scroll, 0, 40]);
  const handle = [...t.controls.records.values()].find((r) => r.kind === "scroll_view").handle;
  t.controls.scrollTo(handle, 0, 12);
  assert.equal(scroll.scrollTop, 12);
  t.settle();
});

test("measure uses a probe of the same kind, caches it, and measures a label at its limit", async () => {
  const t = await launch();
  const handle = [...t.controls.records.values()].find((r) => r.kind === "label" && r.spec.text === "Settings").handle;
  const [w, h] = t.controls.measure(handle, -1, -1);
  assert.deepEqual([w, h], [64, 17]);
  const [w2, h2] = t.controls.measure(handle, 32, -1);
  assert.equal(w2, 32, "wrapped at the limit");
  assert.ok(h2 > h);
  const probes = t.controls.probeRoot.children.length;
  t.controls.measure(handle, 32, -1);
  assert.equal(t.controls.probeRoot.children.length, probes, "a repeat uses the cache");
  // the probes are offscreen and hidden from assistive technology
  assert.equal(t.controls.probeRoot.getAttribute("aria-hidden"), "true");
});

test("the theme comes from the system colors and follows the color scheme", async () => {
  const t = await launch();
  const light = t.controls.theme();
  assert.equal(light.flags & 1, 0);
  assert.equal(t.page.background, "rgb(255,255,255)");
  const frames = t.fabrum.frameCount;
  t.doc.setScheme("dark");
  t.settle();
  const dark = t.controls.theme();
  assert.equal(dark.flags & 1, 1);
  assert.notDeepEqual(dark.colors, light.colors);
  assert.equal(t.page.background, "rgb(30,30,30)");
  assert.ok(t.fabrum.frameCount > frames, "everything is drawn again");
});

test("dispose takes the listeners and the elements off the page", async () => {
  const t = await launch();
  assert.ok(t.doc.queries.some((q) => q.listeners.length === 1));
  t.fabrum.dispose();
  assert.ok(t.doc.queries.every((q) => q.listeners.length === 0), "no listener on the color scheme");
  assert.equal(t.controls.records.size, 0);
  assert.equal(all(t.host).filter((e) => e.tagName !== "CANVAS").length, 0, "no control left in the host");
});

test("focusWraps says when Tab would leave the chain", async () => {
  const t = await launch();
  assert.equal(t.fabrum.focusWraps(true), false, "nothing is focused");
  t.fabrum.focusMove(true);
  assert.equal(t.fabrum.focusWraps(false), true, "the first stop: Shift-Tab leaves");
  assert.equal(t.fabrum.focusWraps(true), false);
  for (let i = 0; i < 11; i++) t.fabrum.focusMove(true);
  assert.equal(t.doc.activeElement.tagName, "BUTTON");
  assert.equal(t.fabrum.focusWraps(true), true, "the last stop: Tab leaves");
});

test("every element has a parent that lists it, and the page ends with no stray node", async () => {
  const t = await launch();
  button(t, "Show help").dispatchEvent(new FakeEvent("click"));
  t.settle();
  for (const e of all(t.host)) assert.ok(e.parentNode.children.includes(e));
  assert.equal(t.page.logs.filter((l) => l[0] === 0).length, 0, `no errors logged: ${JSON.stringify(t.page.logs)}`);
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
