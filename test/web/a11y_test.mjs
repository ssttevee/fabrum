// Tests the accessibility mirror of the web platform in Node, on a fake DOM:
//
//   node test/web/a11y_test.mjs <fabrum.js> <form.wasm>
//
// The first tests feed batches of the wire format to the mirror. The others
// run the form example's wasm module with drawn widgets (and with DOM
// controls) and read the mirror's elements, send actions and check Tab.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";
import { FakeDocument, FakeEvent } from "./fake_dom.mjs";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node a11y_test.mjs <fabrum.js> <form.wasm>");
const { Fabrum, Controls, A11yMirror, ACTIONS, readBatch, exitFocus } = await import(pathToFileURL(path.resolve(scriptPath)));
const wasm = await readFile(wasmPath);

// ---- a writer of the wire format, for batches made by hand ----

class Words {
  constructor() {
    this.bytes = [];
  }
  u32(v) {
    this.bytes.push(v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >>> 24) & 255);
  }
  f32(v) {
    const b = new DataView(new ArrayBuffer(4));
    b.setFloat32(0, v, true);
    this.bytes.push(...new Uint8Array(b.buffer));
  }
  f64(v) {
    const b = new DataView(new ArrayBuffer(8));
    b.setFloat64(0, v, true);
    this.bytes.push(...new Uint8Array(b.buffer));
  }
  id(v) {
    this.u32(Number(BigInt(v) & 0xffffffffn));
    this.u32(Number(BigInt(v) >> 32n));
  }
  str(s) {
    const e = new TextEncoder().encode(s);
    this.u32(e.length);
    this.bytes.push(...e, ...new Array((4 - (e.length % 4)) % 4).fill(0));
  }
  view() {
    return new DataView(new Uint8Array(this.bytes).buffer);
  }
}

const ROLE = { none: 0, group: 1, text: 2, heading: 3, image: 4, button: 5, link: 6, checkbox: 7, switch: 8, radio: 9, slider: 10, progress: 11, text_input: 12, spin_button: 13, popup_button: 14, list: 15, list_item: 16, tab: 17, dialog: 18, menu: 19, menu_item: 20, native: 21 };

function batch({ focused = 0n, removed = [], nodes = [] }) {
  const w = new Words();
  w.u32(1);
  w.id(focused);
  w.u32(removed.length);
  removed.forEach((id) => w.id(id));
  w.u32(nodes.length);
  for (const n of nodes) {
    w.id(n.id);
    w.id(n.parent ?? 0n);
    w.id(n.prev ?? 0n);
    w.u32(ROLE[n.role]);
    let flags = 0;
    const bit = (i, on) => (on ? (flags |= 1 << i) : 0);
    if (n.checked != null) bit(0, true), bit(1, n.checked);
    bit(6, n.disabled);
    bit(8, n.focusable);
    bit(10, n.native != null);
    if (n.domText) bit(14, true);
    if (n.index != null) bit(11, true);
    if (n.count != null) bit(12, true);
    w.u32(flags);
    w.u32(n.actions ?? 0);
    const f = n.frame ?? [0, 0, 10, 10];
    f.forEach((v) => w.f32(v));
    w.u32(n.level ?? 0);
    w.u32(n.index ?? 0);
    w.u32(n.count ?? 0);
    w.id(n.native ?? 0n);
    w.u32(0);
    w.str(n.label ?? "");
    if (n.number) {
      w.u32(2);
      n.number.forEach((v) => w.f64(v));
    } else if (n.text != null) {
      w.u32(1);
      w.str(n.text);
    } else w.u32(0);
  }
  return readBatch(w.view(), new TextDecoder());
}

function mirrorOnly({ isDomOwned } = {}) {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  const calls = [];
  const fabrum = { a11yAction: (lo, hi, kind, arg) => (calls.push([BigInt(lo) | (BigInt(hi) << 32n), kind, arg]), true) };
  const mirror = new A11yMirror({ doc, host, fabrum, isDomOwned });
  return { doc, host, fabrum, mirror, calls };
}

const all = (el, out = []) => {
  for (const c of el.children) {
    out.push(c);
    all(c, out);
  }
  return out;
};
const roleOf = (el) => el.getAttribute("data-fabrum-role");
const textOf = (el) => el.children.find((c) => c.hasAttribute("data-fabrum-a11y-text"))?.textContent ?? "";
const byRole = (t, role, label) => all(t.mirror.root).find((el) => roleOf(el) === role && (label === undefined || textOf(el) === label || el.getAttribute("aria-label") === label));

const tests = [];
const test = (name, fn) => tests.push([name, fn]);

test("a batch round-trips: ids beyond 2^53, frames, flags and values", () => {
  const big = 0xfedc_ba98_7654_3210n;
  const b = batch({ focused: big, removed: [5n], nodes: [{ id: big, role: "slider", label: "Volume", number: [3, 0, 10, 1], frame: [1, 2, 30, 4], focusable: true, actions: 28, index: 2, count: 9 }] });
  assert.equal(b.focused, big);
  assert.deepEqual(b.removed, [5n]);
  const n = b.nodes[0];
  assert.equal(n.id, big);
  assert.equal(n.role, "slider");
  assert.equal(n.label, "Volume");
  assert.deepEqual(n.value, { now: 3, min: 0, max: 10, step: 1 });
  assert.deepEqual(n.frame, { x: 1, y: 2, w: 30, h: 4 });
  assert.equal(n.focusable, true);
  assert.equal(n.index, 2);
  assert.equal(n.count, 9);
  assert.equal(n.checked, null);
});

test("the mirror makes elements with roles, names, states and frames, nested by the tree", () => {
  const t = mirrorOnly();
  t.mirror.apply(
    batch({
      nodes: [
        { id: 1n, role: "list", label: "Names", count: 100, frame: [0, 0, 200, 100] },
        { id: 2n, parent: 1n, role: "list_item", index: 7, count: 100, frame: [0, 20, 200, 20] },
        { id: 3n, parent: 2n, role: "text", label: "name 7", frame: [4, 22, 50, 16] },
        { id: 4n, role: "checkbox", label: "I agree", checked: true, focusable: true, frame: [0, 120, 80, 20] },
        { id: 5n, role: "button", label: "Off", disabled: true, frame: [0, 150, 80, 20] },
        { id: 6n, role: "heading", label: "Settings", level: 1 },
        { id: 7n, role: "image", label: "Logo" },
        { id: 8n, role: "text_input", label: "Name", text: "Ada", focusable: true },
        { id: 9n, role: "progress", label: "Load", number: [0.5, 0, 1, 0.01] },
      ],
    }),
  );
  const list = t.mirror.element(1n);
  assert.equal(list.getAttribute("role"), "list");
  assert.equal(list.getAttribute("aria-label"), "Names");
  assert.equal(list.getAttribute("aria-rowcount"), "100");
  const item = t.mirror.element(2n);
  assert.equal(item.parentNode, list);
  assert.equal(item.getAttribute("aria-posinset"), "8");
  assert.equal(item.getAttribute("aria-setsize"), "100");
  assert.equal(item.style.top, "20px");
  const text = t.mirror.element(3n);
  assert.equal(text.parentNode, item);
  assert.equal(textOf(text), "name 7");
  assert.equal(text.style.top, "2px", "relative to its parent's frame");
  assert.equal(text.style.left, "4px");
  const box = t.mirror.element(4n);
  assert.equal(box.getAttribute("role"), "checkbox");
  assert.equal(box.getAttribute("aria-checked"), "true");
  assert.equal(box.getAttribute("tabindex"), "-1");
  assert.equal(textOf(box), "I agree");
  assert.equal(t.mirror.element(5n).getAttribute("aria-disabled"), "true");
  assert.equal(t.mirror.element(6n).getAttribute("aria-level"), "1");
  assert.equal(t.mirror.element(7n).getAttribute("role"), "img");
  assert.equal(t.mirror.element(7n).getAttribute("aria-label"), "Logo");
  const field = t.mirror.element(8n);
  assert.equal(field.getAttribute("role"), "textbox");
  assert.equal(textOf(field), "Ada");
  assert.equal(field.getAttribute("aria-label"), "Name");
  assert.equal(t.mirror.element(9n).getAttribute("aria-valuenow"), "0.5");
  // hidden from the eye, not from assistive technology
  for (const el of all(t.mirror.root).filter((e) => !e.hasAttribute("data-fabrum-a11y-text"))) {
    assert.ok(el.style.cssText.includes("opacity:0"));
    assert.ok(!el.style.cssText.includes("display:none") && !el.style.cssText.includes("visibility:hidden"));
    assert.equal(el.getAttribute("aria-hidden"), null);
  }
  assert.equal(t.mirror.root.style.pointerEvents ?? "", "");
  assert.ok(t.mirror.root.style.cssText.includes("pointer-events:none"));
});

test("changes update an element in place, removals take it out, and order follows prev", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "text", label: "one" }, { id: 2n, prev: 1n, role: "text", label: "two" }, { id: 3n, prev: 2n, role: "text", label: "three" }] }));
  const el1 = t.mirror.element(1n);
  assert.deepEqual(t.mirror.root.children.map(textOf), ["one", "two", "three"]);
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "text", label: "uno" }] }));
  assert.equal(t.mirror.element(1n), el1, "the same element");
  assert.equal(textOf(el1), "uno");
  // a node moves to the front
  t.mirror.apply(batch({ nodes: [{ id: 3n, role: "text", label: "three" }, { id: 1n, prev: 3n, role: "text", label: "uno" }, { id: 2n, prev: 1n, role: "text", label: "two" }] }));
  assert.deepEqual(t.mirror.root.children.map(textOf), ["three", "uno", "two"]);
  t.mirror.apply(batch({ removed: [1n, 3n] }));
  assert.deepEqual(t.mirror.root.children.map(textOf), ["two"]);
  assert.equal(t.mirror.element(1n), null);
  // a state that goes away leaves no stale attribute
  t.mirror.apply(batch({ nodes: [{ id: 4n, role: "checkbox", label: "c", checked: true }] }));
  assert.equal(t.mirror.element(4n).getAttribute("aria-checked"), "true");
  t.mirror.apply(batch({ nodes: [{ id: 4n, role: "checkbox", label: "c" }] }));
  assert.equal(t.mirror.element(4n).getAttribute("aria-checked"), null);
});

test("a press on a nested element does not press the element around it", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "group", label: "row", actions: 1 }, { id: 2n, parent: 1n, role: "button", label: "inner", actions: 1 }] }));
  t.mirror.element(2n).dispatchEvent(new FakeEvent("click"));
  assert.deepEqual(t.calls.map((c) => c[0]), [2n]);
  // a click on text inside a button presses the button
  t.mirror.apply(batch({ nodes: [{ id: 3n, parent: 1n, prev: 2n, role: "text", label: "x" }] }));
  t.mirror.element(3n).dispatchEvent(new FakeEvent("click"));
  assert.deepEqual(t.calls.map((c) => c[0]), [2n, 1n]);
});

test("a click on an element is a press action, a disabled or inert one is not", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 0x1_0000_0001n, role: "button", label: "Go", actions: 1 }, { id: 2n, role: "text", label: "x" }] }));
  t.mirror.element(0x1_0000_0001n).dispatchEvent(new FakeEvent("click"));
  t.mirror.element(2n).dispatchEvent(new FakeEvent("click"));
  assert.deepEqual(t.calls, [[0x1_0000_0001n, ACTIONS.press, 0]]);
});

test("focus moves between the module and the mirror without echo", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "button", label: "A", focusable: true, actions: 3 }, { id: 2n, prev: 1n, role: "button", label: "B", focusable: true, actions: 3 }] }));
  // the module focuses B
  t.mirror.apply(batch({ focused: 2n, nodes: [] }));
  assert.equal(t.doc.activeElement, t.mirror.element(2n));
  assert.deepEqual(t.calls, [], "no action for the mirror's own move");
  // assistive technology focuses A
  t.mirror.element(1n).focus();
  assert.deepEqual(t.calls, [[1n, ACTIONS.focus, 0]]);
});

test("a unit that the page shows as DOM has no mirror element, nor do its children", () => {
  const t = mirrorOnly({ isDomOwned: (id) => id === 2n });
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "group", label: "g" }, { id: 2n, parent: 1n, role: "text", label: "dom" }, { id: 3n, parent: 2n, role: "link", label: "inner" }, { id: 4n, parent: 1n, prev: 2n, role: "text", label: "kept" }] }));
  assert.equal(t.mirror.element(2n), null);
  assert.equal(t.mirror.element(3n), null);
  assert.ok(t.mirror.element(4n));
  assert.equal(t.mirror.element(1n).children.length, 1);
});

test("the mirror does not take focus from the hidden text input of a drawn editor, nor from a DOM control", () => {
  const t = mirrorOnly();
  // `input.js` puts its textarea in the host, and a DOM control is in the host too
  const area = t.doc.createElement("textarea");
  t.host.appendChild(area);
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "text_input", label: "Notes", text: "x", focusable: true, actions: 3 }] }));
  area.focus();
  t.mirror.apply(batch({ focused: 1n, nodes: [] }));
  assert.equal(t.doc.activeElement, area, "the editor keeps the keyboard");
  assert.deepEqual(t.calls, []);
  // focus in the mirror's own elements, or on the host, does move on
  t.mirror.element(1n).focus();
  t.calls.length = 0;
  t.host.focus();
  t.mirror.apply(batch({ focused: 0n, nodes: [] }));
  t.mirror.apply(batch({ focused: 1n, nodes: [] }));
  assert.equal(t.doc.activeElement, t.mirror.element(1n));
});

test("a node after a skipped sibling is placed after the sibling before that", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "text", label: "A" }, { id: 2n, prev: 1n, role: "native", domText: true, native: 9n }, { id: 3n, prev: 2n, role: "text", label: "C" }] }));
  assert.deepEqual(t.mirror.root.children.map(textOf), ["A", "C"]);
  t.mirror.apply(batch({ nodes: [{ id: 4n, prev: 3n, role: "text", label: "D" }] }));
  assert.deepEqual(t.mirror.root.children.map(textOf), ["A", "C", "D"]);
});

test("the mirror does not take focus from an element outside the host", () => {
  const t = mirrorOnly();
  const menu = t.doc.createElement("button");
  t.doc.body.append(menu);
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "button", label: "A", focusable: true, actions: 3 }] }));
  menu.focus();
  t.mirror.apply(batch({ focused: 1n, nodes: [] }));
  assert.equal(t.doc.activeElement, menu);
});

test("a node marked dom_text has no mirror element: the page shows the text", () => {
  const t = mirrorOnly();
  t.mirror.apply(batch({ nodes: [{ id: 1n, role: "native", domText: true, native: 9n }, { id: 2n, prev: 1n, role: "text", label: "drawn" }] }));
  assert.equal(t.mirror.element(1n), null);
  assert.ok(t.mirror.element(2n));
  assert.equal(t.mirror.root.children.length, 1);
});

test("exitFocus gives the keyboard to the page around the host", () => {
  const doc = new FakeDocument();
  const before = doc.createElement("button");
  const host = doc.createElement("div");
  const inside = doc.createElement("button");
  const after = doc.createElement("a");
  after.setAttribute("href", "#");
  host.append(inside);
  doc.body.append(before, host, after);
  assert.equal(exitFocus(host, true), true);
  assert.equal(doc.activeElement, after);
  assert.equal(exitFocus(host, false), true);
  assert.equal(doc.activeElement, before);
  // an element that cannot take focus is passed over
  const off = doc.createElement("button");
  off.disabled = true;
  off.setAttribute("tabindex", "0");
  doc.body.insertBefore(off, after);
  assert.equal(exitFocus(host, true), true);
  assert.equal(doc.activeElement, after, "the disabled button is passed over");
  after.remove();
  off.remove();
  doc.activeElement = inside;
  assert.equal(exitFocus(host, true), false, "nothing after the host");
  assert.equal(doc.activeElement, null);
});

// ---- the module on a fake page ----

function recordingContext() {
  const ctx = { calls: [], font: "", measureText: (text) => ({ width: 8 * [...text].length, fontBoundingBoxAscent: 12, fontBoundingBoxDescent: 4 }) };
  for (const name of ["save", "restore", "setTransform", "translate", "beginPath", "rect", "clip", "clearRect", "fillRect", "strokeRect", "fill", "stroke", "moveTo", "lineTo", "arcTo", "closePath"]) ctx[name] = (...args) => ctx.calls.push([name, ...args]);
  ctx.fillText = (text) => ctx.calls.push(["fillText", text]);
  return ctx;
}

async function launch({ controls = false, width = 700, height = 500 } = {}) {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  const page = { time: 1000, frames: [], timers: [], nextId: 1, layers: [], logs: [] };
  const env = {
    now: () => page.time,
    random: (bytes) => bytes.fill(3),
    log: (level, text) => page.logs.push([level, text]),
    createMeasureContext: () => recordingContext(),
    createLayer: (index) => {
      const canvas = doc.createElement("canvas");
      canvas.dataset.fabrumLayer = String(index);
      host.appendChild(canvas);
      const layer = { canvas, ctx: recordingContext(), extent: null, resize() {}, place: (e) => ((layer.extent = e), true) };
      page.layers[index] = layer;
      return layer;
    },
    requestAnimationFrame: (cb) => (page.frames.push({ id: page.nextId, cb }), page.nextId++),
    cancelAnimationFrame: (id) => (page.frames = page.frames.filter((f) => f.id !== id)),
    setTimeout: (cb, ms) => (page.timers.push({ id: page.nextId, cb, at: page.time + ms }), page.nextId++),
    clearTimeout: (id) => (page.timers = page.timers.filter((t) => t.id !== id)),
    setBackground: () => {},
  };
  const fabrum = new Fabrum(env);
  if (controls) {
    fabrum.controls = new Controls({ doc, host, fabrum, setBackground: env.setBackground, now: env.now, win: doc.defaultView, focusHost: () => host.focus() });
  }
  const mirror = new A11yMirror({ doc, host, fabrum, controls: fabrum.controls });
  fabrum.a11y = mirror;
  await fabrum.load(wasm);
  assert.ok(fabrum.start(width, height, 1, 0), "the module starts");
  const t = { doc, host, page, fabrum, mirror };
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

test("drawn widgets of the module are in the mirror, with roles, names and states", async () => {
  const t = await launch();
  const save = byRole(t, "button", "Save");
  assert.ok(save, "a Save button");
  assert.equal(save.getAttribute("role"), "button");
  assert.ok(byRole(t, "button", "Show help"));
  const enable = byRole(t, "checkbox", "Enable editing");
  assert.equal(enable.getAttribute("aria-checked"), "true");
  assert.equal(byRole(t, "switch").getAttribute("aria-checked"), "true");
  assert.equal(byRole(t, "slider").getAttribute("aria-valuemax"), "1");
  assert.equal(byRole(t, "spin_button").getAttribute("aria-valuenow"), "3");
  assert.equal(byRole(t, "popup_button").getAttribute("aria-haspopup"), "menu");
  const radios = all(t.mirror.root).filter((el) => roleOf(el) === "radio");
  assert.deepEqual(radios.map(textOf), ["Small", "Medium", "Large"]);
  assert.equal(radios[1].getAttribute("aria-checked"), "true");
  assert.equal(radios[2].getAttribute("aria-posinset"), "3");
  assert.ok(all(t.mirror.root).some((el) => roleOf(el) === "text" && textOf(el).startsWith("Saved 0 times")));
  assert.equal(t.page.logs.filter((l) => l[0] === 0).length, 0, JSON.stringify(t.page.logs));
});

test("a press from assistive technology reaches the app, and the mirror follows", async () => {
  const t = await launch();
  byRole(t, "button", "Save").dispatchEvent(new FakeEvent("click"));
  t.settle();
  assert.ok(all(t.mirror.root).some((el) => roleOf(el) === "text" && textOf(el).startsWith("Saved 1 times")), "the text changed in the mirror");
  // a checkbox press flips its state
  byRole(t, "checkbox", "Enable editing").dispatchEvent(new FakeEvent("click"));
  t.settle();
  assert.equal(byRole(t, "checkbox", "Enable editing").getAttribute("aria-checked"), "false");
  assert.equal(byRole(t, "button", "Save").getAttribute("aria-disabled"), "true");
});

test("Tab moves drawn focus, and leaves the app from the last element", async () => {
  const t = await launch();
  const outside = t.doc.createElement("button");
  t.doc.body.append(outside);
  const { attachKeys } = t;
  assert.equal(attachKeys, undefined);
  // the host's keydown listener is attached by `start`, not by this test: drive the module directly
  assert.equal(t.fabrum.focusWraps(true), false, "nothing is focused yet");
  t.fabrum.focusMove(true);
  t.settle();
  const first = t.doc.activeElement;
  assert.ok(first && first.getAttribute("tabindex") === "-1", "the mirror element of the focused node has DOM focus");
  assert.equal(t.mirror.root.contains(first), true);
  // walk to the end of the chain
  let guard = 0;
  while (!t.fabrum.focusWraps(true) && guard++ < 50) {
    t.fabrum.focusMove(true);
    t.settle();
  }
  assert.ok(guard < 50);
  assert.equal(t.fabrum.focusWraps(true), true, "at the end, Tab would wrap");
  assert.equal(t.fabrum.focusWraps(false), false);
  t.fabrum.blurFocus();
  t.settle();
  assert.equal(t.fabrum.focusWraps(true), false, "no focus: Tab goes to the first element");
  assert.equal(exitFocus(t.host, true), true);
  assert.equal(t.doc.activeElement, outside);
});

test("with DOM controls, a native element is a placeholder that owns its control", async () => {
  const t = await launch({ controls: true });
  const placeholders = all(t.mirror.root).filter((el) => roleOf(el) === "native");
  assert.ok(placeholders.length >= 10, `placeholders: ${placeholders.length}`);
  const owned = placeholders.filter((el) => el.getAttribute("aria-owns"));
  assert.ok(owned.length >= 10, `owned: ${owned.length} of ${placeholders.length}`);
  for (const el of owned) {
    const id = el.getAttribute("aria-owns");
    assert.ok(all(t.host).some((c) => c.getAttribute("id") === id && !t.mirror.root.contains(c)), `a control has id ${id}`);
  }
  // drawn text between the controls is a text node
  assert.ok(all(t.mirror.root).some((el) => roleOf(el) === "text" && textOf(el).startsWith("Saved 0 times")));
  assert.equal(t.page.logs.filter((l) => l[0] === 0).length, 0, JSON.stringify(t.page.logs));
});

test("with no mirror, the module builds no tree", async () => {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  const page = { frames: [], nextId: 1 };
  const env = {
    now: () => 1000,
    random: (b) => b.fill(1),
    log: () => {},
    createMeasureContext: () => recordingContext(),
    createLayer: () => ({ ctx: recordingContext(), resize() {} }),
    requestAnimationFrame: (cb) => (page.frames.push(cb), page.nextId++),
    cancelAnimationFrame: () => {},
    setTimeout: () => 1,
    clearTimeout: () => {},
  };
  const fabrum = new Fabrum(env);
  await fabrum.load(wasm);
  assert.ok(fabrum.start(300, 200, 1, 0));
  for (const cb of page.frames.splice(0)) cb(1016);
  assert.equal(host.children.length, 0);
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log(`ok   ${name}`);
  } catch (error) {
    failed += 1;
    console.log(`FAIL ${name}\n     ${error.stack.split("\n").slice(0, 5).join("\n     ")}`);
  }
}
console.log(`${tests.length - failed} of ${tests.length} passed`);
process.exit(failed ? 1 : 0);
