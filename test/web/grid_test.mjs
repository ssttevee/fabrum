// Runs the grid example in Node, with a fake page: no DOM, no browser.
//
//   node test/web/grid_test.mjs <fabrum.js> <grid.wasm>
//
// It checks the command buffer of a grid: one text command for each run of
// cells, the backgrounds as rectangles, and that one changing row redraws
// only its own damage region, with only the commands that touch it.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node grid_test.mjs <fabrum.js> <grid.wasm>");
const { Fabrum } = await import(pathToFileURL(path.resolve(scriptPath)));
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

const tests = [];
const test = (name, fn) => tests.push([name, fn]);
const texts = (bytes) => decode(bytes).commands.filter((c) => c.op === "text");

test("the first frame draws every row; the fake page measures 8 x 16 cells", async () => {
  const { page, fabrum } = await launch({ width: 640, height: 320 });
  settle(page);
  const first = decode(fabrum.buffers[0]);
  assert.deepEqual(first.damage, [], "the first frame redraws everything");
  const words = first.commands.filter((c) => c.op === "text");
  assert.ok(words.some((t) => t.text.includes("fabrum grid")), "the title row is one text command");
  assert.ok(words.some((t) => t.text === "你"), "the wide characters are drawn");
  // a cell of the grid is 8 pixels wide here: text runs start on its multiples
  for (const t of words) assert.equal(t.x % 8, 0, `the run "${t.text}" starts on a cell`);
  // backgrounds are rectangles: the color swatches and the inverse title
  assert.ok(first.commands.filter((c) => c.op === "rect").length > 10);
  // the monospace family is in the font, and bold in the bold run
  assert.ok(words.every((t) => /monospace|Menlo|Consolas/.test(t.font)));
  assert.ok(words.some((t) => /^700 /.test(t.font)));
});

test("one row changing at 60 Hz redraws only that row", async () => {
  const { page, fabrum } = await launch({ width: 640, height: 320 });
  settle(page);
  const full = decode(fabrum.buffers[0]);
  const before = fabrum.buffers.length;
  // sixteen milliseconds: the fast row's timer, and a frame
  page.advance(16);
  settle(page);
  assert.ok(fabrum.buffers.length > before, "a frame drew");
  const update = decode(fabrum.buffers.at(-1));
  assert.ok(update.damage.length >= 1, "a later frame has damage regions");
  for (const [x, y, w, h] of update.damage) assert.ok(h <= 16 + 4 + 1, `a region is one row tall: ${h}`);
  assert.ok(update.commands.length < full.commands.length / 3, `only the commands of that row and its neighbors: ${update.commands.length} of ${full.commands.length}`);
  const frame = update.commands.filter((c) => c.op === "text").map((t) => t.text);
  assert.ok(frame.some((t) => t.includes("frame")), "the fast row is drawn");
  assert.ok(!frame.some((t) => t.includes("fabrum grid")), "the title row is not");
});

test("the grid takes raw keys when it has focus, Tab included", async () => {
  const { page, fabrum } = await launch({ width: 640, height: 320 });
  settle(page);
  // a press on the grid focuses it
  fabrum.pointer(100, 100, 1, 0);
  fabrum.pointer(100, 100, 0, 0);
  settle(page);
  assert.equal(fabrum.key(0, 0, "Tab", "Tab"), true, "Tab is the grid's, not the page's");
  assert.equal(fabrum.key(2, 0, "Tab", "Tab"), true);
  assert.equal(fabrum.key(0, 0, "x", "KeyX"), true);
  assert.equal(fabrum.key(2, 0, "x", "KeyX"), true);
  settle(page);
  const typed = fabrum.buffers.slice(1).some((b) => texts(b).some((t) => t.text === "x" || t.text.includes("$ x")));
  assert.ok(typed, "the typed key shows in the input row");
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
