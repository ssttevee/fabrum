// Tests the hidden text input of drawn editors (input.js) in Node, with a fake
// page and a fake module:
//
//   node test/web/input_test.mjs <input.js>
//
// The fake module serves the record of `fabrum_text_client` and notes each
// `fabrum_text_edit`. The checks are the events of a browser, in the orders
// that browsers use: typing, Backspace, autocorrect, a composition that ends
// before or after its last `input` event, a selection by the user, and the
// module's text coming back after a frame.
import assert from "node:assert/strict";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
import { FakeDocument, FakeEvent } from "./fake_dom.mjs";

const [, , inputPath] = process.argv;
assert.ok(inputPath, "usage: node input_test.mjs <input.js>");
const { InlineText, Utf, diff, mirrorOwnsKey, watchViewport } = await import(pathToFileURL(path.resolve(inputPath)));

test("Utf converts between UTF-16 units and UTF-8 bytes", () => {
  const text = "aé你😀b";
  assert.equal(Utf.bytes(text, 0), 0);
  assert.equal(Utf.bytes(text, 2), 3);
  assert.equal(Utf.bytes(text, 3), 6);
  assert.equal(Utf.bytes(text, 5), 10);
  assert.equal(Utf.bytes(text, 6), 11);
  assert.equal(Utf.units(text, 3), 2);
  assert.equal(Utf.units(text, 10), 5);
  assert.equal(Utf.units(text, 11), 6);
});

test("diff finds the changed range", () => {
  assert.deepEqual(diff("abc", "abXc"), { from: 2, to: 2, inserted: "X" });
  assert.deepEqual(diff("abc", "ac"), { from: 1, to: 2, inserted: "" });
  assert.deepEqual(diff("abc", "abc!"), { from: 3, to: 3, inserted: "!" });
  assert.deepEqual(diff("teh ", "the "), { from: 1, to: 3, inserted: "he" });
  assert.deepEqual(diff("aa", "a"), { from: 1, to: 2, inserted: "" });
  // a pair of surrogates is not split
  assert.deepEqual(diff("😀", "😁"), { from: 0, to: 2, inserted: "😁" });
  assert.deepEqual(diff("", "x"), { from: 0, to: 0, inserted: "x" });
});

test("the mirror owns typed characters, Backspace and composition keys, not navigation or shortcuts", () => {
  const key = (key, extra = {}) => mirrorOwnsKey({ key, ...extra });
  assert.equal(key("a"), true);
  assert.equal(key("😀"), true);
  assert.equal(key(" "), true);
  assert.equal(key("Backspace"), true);
  assert.equal(key("Delete"), true);
  assert.equal(key("Unidentified", { keyCode: 229 }), true);
  assert.equal(key("a", { isComposing: true }), true);
  assert.equal(key("Backspace", { ctrlKey: true }), false);
  assert.equal(key("Backspace", { altKey: true }), false);
  assert.equal(key("a", { metaKey: true }), false);
  assert.equal(key("z", { ctrlKey: true }), false);
  // Alt+S is a shortcut when the key stays `s`; Option+S on a Mac types `ß`
  assert.equal(key("s", { altKey: true, code: "KeyS" }), false);
  assert.equal(key("ß", { altKey: true, code: "KeyS" }), true);
  assert.equal(key("s", { code: "KeyS" }), true);
  assert.equal(key("Enter"), false);
  assert.equal(key("ArrowLeft"), false);
  assert.equal(key("Tab"), false);
  assert.equal(key("Escape"), false);
});

/** A textarea with a selection, on the fake DOM. */
function makeTextarea(el) {
  let value = "";
  let start = 0;
  let end = 0;
  let direction = "none";
  Object.defineProperties(el, {
    value: { get: () => value, set: (v) => ((value = String(v)), (start = end = value.length)), configurable: true },
    selectionStart: { get: () => start, configurable: true },
    selectionEnd: { get: () => end, configurable: true },
    selectionDirection: { get: () => direction, configurable: true },
  });
  el.setSelectionRange = (s, e, d = "none") => {
    start = s;
    end = e;
    direction = d;
  };
  // the browser's own edit of the text, as typing does
  el.userEdit = (next, caret) => {
    value = next;
    start = end = caret ?? next.length;
  };
  return el;
}

/** The record that `fabrum_text_client` writes. */
function record({ id = 1, text, anchor = 0, head = anchor, flags = 1, x = 10, y = 20, w = 2, h = 18 }) {
  const body = new TextEncoder().encode(text);
  const bytes = new Uint8Array(44 + body.length);
  const view = new DataView(bytes.buffer);
  view.setUint32(0, 1, true);
  view.setUint32(4, flags, true);
  view.setUint32(8, id, true);
  view.setUint32(12, 0, true);
  [x, y, w, h].forEach((v, i) => view.setFloat32(16 + 4 * i, v, true));
  view.setUint32(32, anchor, true);
  view.setUint32(36, head, true);
  view.setUint32(40, body.length, true);
  bytes.set(body, 44);
  return bytes;
}

function setup() {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  const realCreate = doc.createElement.bind(doc);
  doc.createElement = (tag) => (tag === "textarea" ? makeTextarea(realCreate(tag)) : realCreate(tag));
  const memory = { buffer: new ArrayBuffer(1 << 16) };
  const state = { bytes: null, edits: [], focusHost: 0, flushes: 0 };
  const fabrum = {
    memory,
    exports: {
      fabrum_scratch: () => 1024,
      fabrum_alloc: () => 4096,
      fabrum_free: () => {},
      fabrum_text_edit: () => 1,
      fabrum_text_client: (ptr, cap) => {
        if (!state.bytes) return 0;
        if (cap >= state.bytes.length) new Uint8Array(memory.buffer, ptr, state.bytes.length).set(state.bytes);
        return state.bytes.length;
      },
    },
    textEdit: (kind, a, b, text) => state.edits.push([["commit", "preedit", "replace", "select", "command"][kind], a, b, text]),
    flush: () => state.flushes++,
  };
  const input = new InlineText({ fabrum, host, focusHost: () => state.focusHost++ });
  /** The module's frame: the editor shows `fields`. */
  const frame = (fields) => {
    state.bytes = fields ? record(fields) : null;
    input.sync();
  };
  const fire = (type, init = {}) => input.mirror.dispatchEvent(new FakeEvent(type, init));
  return { doc, host, state, input, frame, fire, edits: () => state.edits.splice(0) };
}

test("the mirror follows the focused editor: text, selection, place, and the keyboard", () => {
  const t = setup();
  assert.equal(InlineText.supported({ exports: {} }), false);
  t.frame(null);
  assert.equal(t.input.mirror, null);
  t.frame({ text: "héllo", anchor: 1, head: 4 });
  const m = t.input.mirror;
  assert.equal(m.value, "héllo");
  assert.equal(m.selectionStart, 1);
  assert.equal(m.selectionEnd, 3);
  assert.equal(m.selectionDirection, "forward");
  assert.equal(m.style.left, "10px");
  assert.equal(m.style.top, "20px");
  assert.equal(t.doc.activeElement, m);
  // a reversed selection, and bytes of two-byte characters
  t.frame({ text: "héllo", anchor: 4, head: 1 });
  assert.equal(m.selectionDirection, "backward");
  assert.equal(m.selectionStart, 1);
  t.frame({ text: "héllo", anchor: 3, head: 3 });
  assert.equal(m.selectionStart, 2);
  // no change: no write
  const writes = m.valueWrites;
  t.frame({ text: "héllo", anchor: 3, head: 3 });
  assert.equal(m.valueWrites, writes);
  // the editor loses focus: the mirror goes, and the keyboard goes back to the host
  t.frame(null);
  assert.equal(t.input.mirror, null);
  assert.equal(t.state.focusHost, 1);
});

test("typing is a commit at the caret, Backspace a replacement, and the selection follows", () => {
  const t = setup();
  t.frame({ text: "ab", anchor: 2 });
  t.input.mirror.userEdit("abc");
  t.fire("input");
  assert.deepEqual(t.edits(), [["commit", 0, 0, "c"]]);
  t.frame({ text: "abc", anchor: 3 });
  t.input.mirror.userEdit("ab");
  t.fire("input");
  assert.deepEqual(t.edits(), [["replace", 2, 3, ""]]);
  // the caret was not at the end of the typed text: the selection is sent
  t.frame({ text: "ab", anchor: 2 });
  t.input.mirror.userEdit("aXb", 1);
  t.fire("input");
  const sent = t.edits();
  assert.deepEqual(sent[0], ["select", 1, 1, ""]);
  assert.deepEqual(sent[1], ["commit", 0, 0, "X"]);
  assert.deepEqual(sent.at(-1), ["select", 1, 1, ""]);
});

test("autocorrect replaces a word, with byte offsets", () => {
  const t = setup();
  t.frame({ text: "é teh ", anchor: 7 });
  t.input.mirror.userEdit("é the ");
  t.fire("input");
  // the browser's caret is at the end, not after the new text: the selection follows
  assert.deepEqual(t.edits(), [["replace", 4, 6, "he"], ["select", 7, 7, ""]]);
});

test("a composition sends pre-edits and one commit, whatever the order of its last events", () => {
  for (const order of ["input-first", "end-first"]) {
    const t = setup();
    t.frame({ text: "ab", anchor: 2 });
    const m = t.input.mirror;
    t.fire("compositionstart");
    m.userEdit("abn");
    t.fire("compositionupdate", { data: "n" });
    t.fire("input", { isComposing: true });
    m.userEdit("abni");
    t.fire("compositionupdate", { data: "ni" });
    t.fire("input", { isComposing: true });
    // a frame during the composition must not touch the mirror
    t.frame({ text: "ab", anchor: 2 });
    assert.equal(m.value, "abni");
    m.userEdit("ab你");
    if (order === "input-first") {
      t.fire("input", { isComposing: false });
      t.fire("compositionend", { data: "你" });
    } else {
      t.fire("compositionend", { data: "你" });
      t.fire("input", { isComposing: false });
    }
    assert.deepEqual(t.edits(), [
      ["preedit", 0xffffffff, 0xffffffff, "n"],
      ["preedit", 0xffffffff, 0xffffffff, "ni"],
      ["commit", 0, 0, "你"],
    ], order);
  }
});

test("a composition that the user cancels clears the pre-edit and keeps the module's text", () => {
  const t = setup();
  t.frame({ text: "ab", anchor: 2 });
  const m = t.input.mirror;
  t.fire("compositionstart");
  m.userEdit("abn");
  t.fire("compositionupdate", { data: "n" });
  m.userEdit("ab");
  t.fire("compositionend", { data: "" });
  assert.deepEqual(t.edits(), [["preedit", 0xffffffff, 0xffffffff, "n"], ["preedit", 0xffffffff, 0xffffffff, ""]]);
  assert.equal(m.value, "ab");
});

test("a selection by the user goes to the module once, and a selection of the module does not come back", () => {
  const t = setup();
  t.frame({ text: "hello", anchor: 5 });
  const m = t.input.mirror;
  m.setSelectionRange(1, 3, "backward");
  m.dispatchEvent(new FakeEvent("select"));
  assert.deepEqual(t.edits(), [["select", 3, 1, ""]]);
  m.dispatchEvent(new FakeEvent("select"));
  assert.deepEqual(t.edits(), []);
  // the module moves the selection: the mirror takes it and sends nothing
  t.frame({ text: "hello", anchor: 0, head: 5 });
  m.dispatchEvent(new FakeEvent("select"));
  assert.deepEqual(t.edits(), []);
  assert.equal(m.selectionStart, 0);
  assert.equal(m.selectionEnd, 5);
});

test("Enter, undo and redo go to the module as commands, and a text that the module changed comes back", () => {
  const t = setup();
  t.frame({ text: "ab", anchor: 2 });
  for (const [inputType, command] of [["insertParagraph", 0], ["insertLineBreak", 1], ["historyUndo", 2], ["historyRedo", 3]]) {
    const event = new FakeEvent("beforeinput", { inputType });
    t.input.mirror.dispatchEvent(event);
    assert.equal(event.defaultPrevented, true, inputType);
    assert.deepEqual(t.edits(), [["command", command, 0, ""]]);
  }
  // the module did not take the edit: its text overwrites the mirror's
  t.input.mirror.userEdit("abc");
  t.fire("input");
  t.edits();
  t.frame({ text: "ab", anchor: 2 });
  assert.equal(t.input.mirror.value, "ab");
});

test("a keyboard that the user hid is not forced back until the next tap", () => {
  const t = setup();
  t.frame({ text: "ab", anchor: 2 });
  t.fire("blur");
  t.doc.activeElement = null;
  t.frame({ text: "ab", anchor: 2 });
  assert.equal(t.doc.activeElement, null);
  t.input.tap();
  assert.equal(t.state.flushes, 1);
  t.state.bytes = record({ text: "ab", anchor: 2 });
  t.input.tap();
  assert.equal(t.doc.activeElement, t.input.mirror);
});

test("a key that the mirror owns does not reach the host", () => {
  const t = setup();
  t.frame({ text: "", anchor: 0 });
  let seen = [];
  t.host.addEventListener("keydown", (e) => seen.push(e.key));
  t.input.mirror.dispatchEvent(new FakeEvent("keydown", { key: "a" }));
  t.input.mirror.dispatchEvent(new FakeEvent("keydown", { key: "Backspace" }));
  t.input.mirror.dispatchEvent(new FakeEvent("keydown", { key: "ArrowLeft" }));
  t.input.mirror.dispatchEvent(new FakeEvent("keydown", { key: "Enter" }));
  assert.deepEqual(seen, ["ArrowLeft", "Enter"]);
});

test("the safe area and the visual viewport", () => {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  // the host fills the window
  host.style.height = "800px";
  host.style.transform = "";
  const listeners = new Map();
  const vv = { height: 800, offsetTop: 0, scale: 1, addEventListener: (t, f) => listeners.set(t, f), removeEventListener: () => {} };
  const padding = { top: "47px", right: "0px", bottom: "34px", left: "0px" };
  const win = {
    innerHeight: 800,
    visualViewport: vv,
    addEventListener: () => {},
    removeEventListener: () => {},
    getComputedStyle: () => ({ paddingTop: padding.top, paddingRight: padding.right, paddingBottom: padding.bottom, paddingLeft: padding.left }),
  };
  const calls = [];
  const fabrum = { setSafeArea: (...insets) => calls.push(insets) };
  const watch = watchViewport({ fabrum, host, win });
  assert.deepEqual(calls.pop(), [47, 0, 34, 0]);
  // the keyboard covers 300 points: the host is as high as what shows, and the home indicator is under it
  vv.height = 500;
  listeners.get("resize")();
  assert.equal(host.style.height, "500px");
  assert.equal(watch.inset, 300);
  assert.deepEqual(calls.pop(), [47, 0, 0, 0]);
  // a pinch zoom is not a keyboard
  vv.scale = 2;
  listeners.get("resize")();
  assert.equal(host.style.height, "800px");
  assert.equal(watch.inset, 0);
  vv.scale = 1;
  // iOS pans the visual viewport over the page
  vv.height = 450;
  vv.offsetTop = 40;
  listeners.get("scroll")();
  assert.equal(host.style.height, "450px");
  assert.equal(host.style.transform, "translateY(40px)");
  // the keyboard goes
  vv.height = 800;
  vv.offsetTop = 0;
  listeners.get("resize")();
  assert.equal(host.style.height, "800px");
  assert.equal(host.style.transform, "");
  assert.deepEqual(calls.pop(), [47, 0, 34, 0]);
  // a small difference is the toolbar of the browser
  vv.height = 760;
  listeners.get("resize")();
  assert.equal(host.style.height, "800px");
  watch.dispose();
});

test("a host inside a page keeps its size and place when the keyboard shows", () => {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  host.style.top = "100px";
  host.style.height = "300px";
  host.style.transform = "scale(1)";
  const listeners = new Map();
  const vv = { height: 800, offsetTop: 0, scale: 1, addEventListener: (t, f) => listeners.set(t, f), removeEventListener: () => {} };
  const win = {
    innerHeight: 800,
    visualViewport: vv,
    addEventListener: () => {},
    removeEventListener: () => {},
    getComputedStyle: () => ({ paddingTop: "0px", paddingRight: "0px", paddingBottom: "0px", paddingLeft: "0px" }),
  };
  watchViewport({ fabrum: { setSafeArea: () => {} }, host, win });
  vv.height = 400;
  listeners.get("resize")();
  assert.equal(host.style.height, "300px");
  assert.equal(host.style.transform, "scale(1)");
});

test("a transform of a full window host stays when the page pans", () => {
  const doc = new FakeDocument();
  const host = doc.createElement("div");
  doc.body.append(host);
  host.style.height = "800px";
  host.style.transform = "scale(1)";
  const listeners = new Map();
  const vv = { height: 800, offsetTop: 0, scale: 1, addEventListener: (t, f) => listeners.set(t, f), removeEventListener: () => {} };
  const win = {
    innerHeight: 800,
    visualViewport: vv,
    addEventListener: () => {},
    removeEventListener: () => {},
    getComputedStyle: () => ({ paddingTop: "0px", paddingRight: "0px", paddingBottom: "0px", paddingLeft: "0px" }),
  };
  watchViewport({ fabrum: { setSafeArea: () => {} }, host, win });
  vv.height = 450;
  vv.offsetTop = 40;
  listeners.get("scroll")();
  assert.equal(host.style.transform, "scale(1) translateY(40px)");
  vv.height = 800;
  vv.offsetTop = 0;
  listeners.get("resize")();
  assert.equal(host.style.transform, "scale(1)");
  assert.equal(host.style.height, "800px");
});

test("a composition does not carry over to another editor", () => {
  const t = setup();
  t.frame({ id: 1, text: "ab", anchor: 2 });
  const m = t.input.mirror;
  t.fire("compositionstart");
  m.userEdit("abn");
  t.fire("compositionupdate", { data: "n" });
  t.edits();
  // a tap on another editor: the old composition ends without a commit
  t.frame({ id: 2, text: "xyz", anchor: 3 });
  assert.deepEqual(t.edits(), [["preedit", 0xffffffff, 0xffffffff, ""]]);
  assert.equal(t.input.composing, false);
  assert.equal(t.input.mirror.value, "xyz");
  t.fire("compositionend", { data: "n" });
  assert.deepEqual(t.edits(), []);
});

test("owns tells the mirror from another element", () => {
  const t = setup();
  assert.equal(t.input.owns(null), false);
  t.frame({ text: "a", anchor: 0, head: 0 });
  assert.equal(t.input.owns(t.input.mirror), true);
  assert.equal(t.input.owns(t.host), false);
});
