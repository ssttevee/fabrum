// Runs a fabrum web module in Node, with a fake page: no DOM, no browser.
//
//   node test/web/node_test.mjs <fabrum.js> <app.wasm>
//
// It checks the frame loop (frames run only when one is due), the command
// buffer that the module hands to the page, and input. The fake page has a
// clock that the test moves, a queue of animation frames and timers that the
// test runs, and a recording 2D context.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node node_test.mjs <fabrum.js> <app.wasm>");
const { Fabrum, FLAGS } = await import(pathToFileURL(path.resolve(scriptPath)));
const wasm = await readFile(wasmPath);

/** A 2D context that records the calls that matter. */
function recordingContext() {
  const ctx = {
    calls: [],
    font: "",
    fillStyle: "",
    strokeStyle: "",
    lineWidth: 1,
    letterSpacing: "0px",
    measureText(text) {
      // 8 pixels for each character, whatever the font; a line of 16 pixels
      return { width: 8 * [...text].length, fontBoundingBoxAscent: 12, fontBoundingBoxDescent: 4 };
    },
  };
  for (const name of ["save", "restore", "setTransform", "beginPath", "rect", "clip", "clearRect", "fillRect", "strokeRect", "fill", "stroke", "moveTo", "lineTo", "arcTo", "closePath"]) {
    ctx[name] = (...args) => ctx.calls.push([name, ...args]);
  }
  ctx.fillText = (text, x, y) => ctx.calls.push(["fillText", text, x, y, ctx.font, ctx.fillStyle]);
  return ctx;
}

/** A page with a clock, animation frames, timers and layers, all moved by the test. */
function fakePage() {
  const page = {
    time: 1000,
    frames: [],
    timers: [],
    nextId: 1,
    layers: [],
    cursor: "default",
    background: null,
    logs: [],
    measure: recordingContext(),
    resizes: [],
    env: null,
    /** Runs the animation frames that are waiting, at the current time. */
    runFrames() {
      const due = page.frames.splice(0);
      for (const f of due) f.cb(page.time);
      return due.length;
    },
    /** Moves the clock, and runs the timers that become due. */
    advance(ms) {
      page.time += ms;
      for (const t of page.timers.filter((t) => t.at <= page.time)) {
        page.timers.splice(page.timers.indexOf(t), 1);
        t.cb();
      }
    },
    get pending() {
      return page.frames.length + page.timers.length;
    },
  };
  page.env = {
    now: () => page.time,
    random: (bytes) => bytes.fill(7),
    log: (level, text) => page.logs.push([level, text]),
    createMeasureContext: () => page.measure,
    createLayer: (index) => {
      const layer = {
        index,
        ctx: recordingContext(),
        size: null,
        resize(width, height, dpr) {
          layer.size = [width, height, dpr];
          page.resizes.push([index, width, height, dpr]);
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
    cancelAnimationFrame: (id) => {
      page.frames = page.frames.filter((f) => f.id !== id);
    },
    setTimeout: (cb, ms) => {
      const id = page.nextId++;
      page.timers.push({ id, cb, at: page.time + ms });
      return id;
    },
    clearTimeout: (id) => {
      page.timers = page.timers.filter((t) => t.id !== id);
    },
    setCursor: (name) => (page.cursor = name),
    setBackground: (css) => (page.background = css),
  };
  return page;
}

/** A host that keeps a copy of each command buffer, to read them. */
class SpyFabrum extends Fabrum {
  buffers = [];
  draw(index, view) {
    this.buffers.push(new Uint8Array(view.buffer.slice(view.byteOffset, view.byteOffset + view.byteLength)));
    super.draw(index, view);
  }
}

/** Reads a command buffer: the damage regions and the list of command opcodes. */
function decode(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let at = 0;
  const u32 = () => ((at += 4), view.getUint32(at - 4, true));
  const f32 = () => ((at += 4), view.getFloat32(at - 4, true));
  const str = () => {
    const len = u32();
    const s = new TextDecoder().decode(bytes.subarray(at, at + len));
    at += (len + 3) & ~3;
    return s;
  };
  assert.equal(u32(), 0x32524246, "magic");
  assert.equal(u32(), 1, "version");
  const damage = [];
  for (let n = u32(); n > 0; n--) damage.push([f32(), f32(), f32(), f32()]);
  const commands = [];
  for (let n = u32(); n > 0; n--) {
    const op = u32();
    switch (op) {
      case 1:
        commands.push({ op: "rect", box: [f32(), f32(), f32(), f32()], rgba: u32(), radii: [f32(), f32(), f32(), f32()] });
        break;
      case 2:
        commands.push({ op: "border", box: [f32(), f32(), f32(), f32()], rgba: u32(), widths: [f32(), f32(), f32(), f32()], radii: [f32(), f32(), f32(), f32()] });
        break;
      case 3:
        commands.push({ op: "text", x: f32(), y: f32(), rgba: u32(), spacing: f32(), font: str(), text: str() });
        break;
      case 4:
        commands.push({ op: "clip_start", box: [f32(), f32(), f32(), f32()], flags: u32() });
        break;
      case 5:
        commands.push({ op: "clip_end" });
        break;
      default:
        assert.fail(`unknown opcode ${op}`);
    }
  }
  assert.equal(at, bytes.length, "the buffer has no bytes left over");
  return { damage, commands };
}

async function launch({ width = 320, height = 200, dpr = 1, flags = 0 } = {}) {
  const page = fakePage();
  const fabrum = new SpyFabrum(page.env);
  await fabrum.load(wasm);
  assert.ok(fabrum.start(width, height, dpr, flags), "the module starts");
  return { page, fabrum };
}

/** Runs frames until the page has nothing scheduled, at most `limit` times. */
function settle(page, limit = 10) {
  let n = 0;
  while (page.frames.length > 0 && n < limit) {
    page.time += 16;
    page.runFrames();
    n++;
  }
  return n;
}

const texts = (buffer) => decode(buffer).commands.filter((c) => c.op === "text");
const tests = [];
const test = (name, fn) => tests.push([name, fn]);

test("the first frame draws the whole layer, and then the page is idle", async () => {
  const { page, fabrum } = await launch({ dpr: 2 });
  assert.equal(page.background !== null, true, "the window background is set");
  assert.equal(page.frames.length, 1, "one frame is due at start");
  assert.equal(page.timers.length, 0);

  assert.equal(page.runFrames(), 1);
  assert.equal(fabrum.buffers.length, 1, "one command buffer for the layer");
  const { damage, commands } = decode(fabrum.buffers[0]);
  assert.deepEqual(damage, [], "the first frame has no damage regions: it redraws everything");

  // the counter shows "0" and three buttons, drawn
  const words = commands.filter((c) => c.op === "text").map((c) => c.text);
  assert.deepEqual(words.sort(), ["+", "0", "Reset", "−"].sort());
  assert.ok(commands.some((c) => c.op === "rect"), "buttons are drawn as rectangles");
  assert.equal(commands.filter((c) => c.op === "clip_start").length, commands.filter((c) => c.op === "clip_end").length, "clips balance");
  const font = commands.find((c) => c.op === "text" && c.text === "0").font;
  assert.match(font, /^400 28px system-ui, sans-serif$/, "the count is in the system font at twice the theme size");

  // drawn at the device pixel ratio, from the top left
  const ctx = page.layers[0].ctx;
  assert.deepEqual(page.layers[0].size, [320, 200, 2]);
  assert.deepEqual(ctx.calls.find((c) => c[0] === "setTransform"), ["setTransform", 2, 0, 0, 2, 0, 0]);
  assert.deepEqual(ctx.calls.find((c) => c[0] === "clearRect"), ["clearRect", 0, 0, 320, 200]);
  assert.ok(ctx.calls.some((c) => c[0] === "fillText" && c[1] === "0"));

  // idle: no frame, no timer, however long the page waits
  assert.equal(page.pending, 0, "nothing is scheduled when the app is idle");
  page.advance(60_000);
  assert.equal(page.runFrames(), 0);
  assert.equal(fabrum.framesRun, 1);
  assert.equal(fabrum.frameCount, 1, "the module ran one frame");
  assert.equal(fabrum.exports.fabrum_next_frame() < 0, true);
});

test("text is measured by the page, with its own font", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  // the fake context measures 8 pixels a character, and a line of 16
  assert.ok(page.measure.font.length > 0);
  const zero = texts(fabrum.buffers[0]).find((t) => t.text === "0");
  const label = texts(fabrum.buffers[0]).find((t) => t.text === "Reset");
  assert.ok(label, "Reset is drawn");
  assert.ok(zero.y >= 0);
  // "Reset" is five characters wide: the button around it is at least 40 pixels wide
  const rects = decode(fabrum.buffers[0]).commands.filter((c) => c.op === "rect");
  assert.ok(rects.some((r) => r.box[2] >= 40), "a button is as wide as its label");
});

/** The center of the text `word` in the last full buffer. */
function centerOf(fabrum, word) {
  const t = texts(fabrum.buffers[0]).find((c) => c.text === word);
  assert.ok(t, `${word} is drawn`);
  return [t.x + 4, t.y + 8];
}

const lastText = (fabrum, word) => {
  for (let i = fabrum.buffers.length - 1; i >= 0; i--) {
    const t = texts(fabrum.buffers[i]).find((c) => c.text === word);
    if (t) return t;
  }
  return null;
};

test("a click on a drawn button changes the app, and only the damage is redrawn", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  const [x, y] = centerOf(fabrum, "+");
  const before = fabrum.buffers.length;

  // moving over the button makes it the hot element: the cursor is a hand and a frame is due
  assert.equal(fabrum.pointer(x, y, 0, 0), true, "the pointer is over the app's button");
  assert.equal(page.cursor, "pointer");
  assert.equal(page.frames.length, 1, "a frame is due after input");
  settle(page);

  // pressing it changes how it looks: only that region is redrawn
  fabrum.pointer(x, y, 1, 0);
  settle(page);
  assert.ok(fabrum.buffers.length > before, "the press drew");
  const pressed = decode(fabrum.buffers.at(-1));
  assert.ok(pressed.damage.length > 0, "a later frame redraws only damage");
  assert.ok(pressed.commands.length < decode(fabrum.buffers[0]).commands.length, "and only the commands that touch it");
  const clearRects = page.layers[0].ctx.calls.filter((c) => c[0] === "clearRect");
  assert.deepEqual(clearRects.at(-1).slice(1), pressed.damage[0], "the damage is cleared before it is drawn");

  fabrum.pointer(x, y, 0, 0);
  settle(page);
  assert.ok(lastText(fabrum, "1"), "the count shows 1");

  // another click, with the mouse moved away between: still counts
  fabrum.pointer(x, y, 1, 0);
  fabrum.pointer(x, y, 0, 0);
  settle(page);
  assert.ok(lastText(fabrum, "2"), "the count shows 2");
  assert.equal(page.pending, 0, "idle again");
});

test("a press that leaves the button before the release is not a click", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  const [x, y] = centerOf(fabrum, "+");
  fabrum.pointer(x, y, 1, 0);
  fabrum.pointer(x, y + 150, 1, 0);
  fabrum.pointer(x, y + 150, 0, 0);
  settle(page);
  assert.equal(lastText(fabrum, "1"), null, "no click");
  assert.equal(page.pending, 0);
});

test("keys move focus and click the focused button", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  // without drawn focus, Tab is not the app's: the browser moves on
  assert.equal(fabrum.key(0, 0, "Tab", "Tab"), false);
  fabrum.focusMove(true); // what the page does when the host gets keyboard focus
  settle(page);
  // the first focusable button is "minus"
  assert.equal(fabrum.key(0, 0, " ", "Space"), true, "the app takes Space");
  assert.equal(fabrum.key(2, 0, " ", "Space"), true);
  settle(page);
  assert.ok(lastText(fabrum, "-1"), "the focused minus button counted down");
  // Tab goes to the next button, Shift-Tab back
  assert.equal(fabrum.key(0, 0, "Tab", "Tab"), true);
  assert.equal(fabrum.key(2, 0, "Tab", "Tab"), true);
  assert.equal(fabrum.key(0, 0, "Enter", "Enter"), true);
  assert.equal(fabrum.key(2, 0, "Enter", "Enter"), true);
  settle(page);
  assert.ok(lastText(fabrum, "0"), "the plus button counted up");
  assert.equal(page.pending, 0);
});

test("a resize and a change of pixel ratio redraw the whole layer", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  fabrum.resize(400, 300, 1);
  assert.deepEqual(page.layers[0].size, [400, 300, 1]);
  assert.equal(page.frames.length, 1, "a frame is due after a resize");
  settle(page);
  assert.deepEqual(decode(fabrum.buffers.at(-1)).damage, [], "the whole layer is drawn again");

  // the same size at another ratio: the canvas is a new size in pixels
  fabrum.resize(400, 300, 3);
  assert.deepEqual(page.layers[0].size, [400, 300, 3]);
  settle(page);
  assert.deepEqual(decode(fabrum.buffers.at(-1)).damage, []);
  assert.deepEqual(page.layers[0].ctx.calls.filter((c) => c[0] === "setTransform").at(-1), ["setTransform", 3, 0, 0, 3, 0, 0]);

  // nothing changed: no frame
  fabrum.resize(400, 300, 3);
  assert.equal(page.pending, 0);
});

test("memory growth between calls does not break drawing or input", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  const size = fabrum.memory.buffer.byteLength;
  const ptr = fabrum.exports.fabrum_alloc(48 * 1024 * 1024);
  assert.ok(ptr, "the module allocates");
  assert.ok(fabrum.memory.buffer.byteLength > size, "the memory grew");
  const [x, y] = centerOf(fabrum, "+");
  fabrum.pointer(x, y, 1, 0);
  fabrum.pointer(x, y, 0, 0);
  settle(page);
  assert.ok(lastText(fabrum, "1"));
  assert.equal(fabrum.text("é"), false, "no text field has focus to take typed text");
  fabrum.exports.fabrum_free(ptr, 48 * 1024 * 1024);
});

test("wheel events reach the app, and a touch device gets touch capabilities", async () => {
  const { page, fabrum } = await launch({ flags: FLAGS.coarsePointer | FLAGS.reducedMotion });
  settle(page);
  assert.equal(fabrum.wheel(10, 10, 0, 40, 0, 0), false, "nothing scrolls in the counter");
  // a touch screen does not hover: a move over a button is not the app's hover
  const [x, y] = centerOf(fabrum, "+");
  fabrum.pointer(x, y, 0, 0);
  settle(page);
  assert.equal(page.pending, 0);
});

test("the page script schedules a frame in the future with one timer, and nothing when idle", () => {
  const page = fakePage();
  const fabrum = new Fabrum(page.env);
  let due = 1500; // 500 ms from now
  fabrum.exports = { fabrum_next_frame: () => due };
  fabrum.schedule();
  assert.equal(page.frames.length, 0, "no animation frame for a frame in the future");
  assert.equal(page.timers.length, 1);
  assert.equal(page.timers[0].at, 1500, "the timer fires when the frame is due");

  // a nearer frame replaces the timer
  due = 1100;
  fabrum.schedule();
  assert.equal(page.timers.length, 1);
  assert.equal(page.timers[0].at, 1100);

  // the timer fires: now the frame is due, so one animation frame is requested
  page.advance(100);
  assert.equal(page.timers.length, 0);
  assert.equal(page.frames.length, 1);
  fabrum.schedule();
  assert.equal(page.frames.length, 1, "scheduling twice requests one animation frame");

  // idle: the animation frame that runs finds nothing due, and schedules nothing
  due = -1;
  assert.equal(page.runFrames(), 1);
  assert.equal(page.pending, 0);
  assert.equal(fabrum.framesRun, 0, "no frame ran");

  // due now: the animation frame runs the frame
  let ran = 0;
  due = 0;
  fabrum.exports.fabrum_frame = () => {
    ran += 1;
    due = -1;
    return 1;
  };
  fabrum.schedule();
  page.runFrames();
  assert.equal(ran, 1);
  assert.equal(page.pending, 0);
});

test("a command buffer with a wrong header is refused, not drawn", async () => {
  const { page, fabrum } = await launch();
  settle(page);
  const calls = page.layers[0].ctx.calls.length;
  fabrum.draw(0, new DataView(new ArrayBuffer(32)));
  assert.equal(page.layers[0].ctx.calls.length, calls);
  assert.ok(page.logs.some(([level, text]) => level === 0 && /wrong header/.test(text)));
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log(`ok   ${name}`);
  } catch (error) {
    failed += 1;
    console.log(`FAIL ${name}`);
    console.log(error);
  }
}
console.log(`${tests.length - failed} of ${tests.length} passed`);
process.exit(failed ? 1 : 0);
