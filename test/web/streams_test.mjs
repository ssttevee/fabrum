// Runs the stream example in Node, with a fake page: streams (`Update.runStream`),
// their back pressure and cancel, and the page side of `streamSend`.
//
//   node test/web/streams_test.mjs <fabrum.js> <stream.wasm>
//
// The example's buttons are drawn (no DOM controls), so the test finds a button by
// the position of its label in the drawing calls, and clicks there.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node streams_test.mjs <fabrum.js> <stream.wasm>");
const { Fabrum } = await import(pathToFileURL(path.resolve(scriptPath)));
const wasm = await readFile(wasmPath);

function recordingContext() {
  const ctx = {
    calls: [],
    font: "",
    fillStyle: "",
    strokeStyle: "",
    lineWidth: 1,
    letterSpacing: "0px",
    measureText(text) {
      return { width: 8 * [...text].length, fontBoundingBoxAscent: 12, fontBoundingBoxDescent: 4 };
    },
  };
  for (const name of ["save", "restore", "setTransform", "beginPath", "rect", "clip", "clearRect", "fillRect", "strokeRect", "fill", "stroke", "moveTo", "lineTo", "arcTo", "closePath"]) {
    ctx[name] = (...args) => ctx.calls.push([name, ...args]);
  }
  ctx.fillText = (text, x, y) => ctx.calls.push(["fillText", text, x, y]);
  return ctx;
}

/** A page with animation frames that the test runs, and the app's own JS. */
function fakePage(extra = {}) {
  const page = { frames: [], nextId: 1, layers: [], logs: [], measure: recordingContext() };
  page.env = {
    now: () => 1000,
    random: (bytes) => bytes.fill(7),
    log: (level, text) => page.logs.push(text),
    createMeasureContext: () => page.measure,
    createLayer: (index) => {
      const layer = { index, ctx: recordingContext(), resize() {} };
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
    setTimeout: () => page.nextId++,
    clearTimeout: () => {},
    ...extra,
  };
  return page;
}

/** Runs the frames that wait, until none is left. */
function settle(page) {
  for (let n = 0; page.frames.length > 0 && n < 20; n++) {
    const due = page.frames.splice(0);
    for (const f of due) f.cb(1000);
  }
}

/** Lets the microtasks of the page's promises run. */
const tick = async () => {
  for (let i = 0; i < 5; i++) await new Promise((resolve) => setImmediate(resolve));
};

function deferred() {
  let resolve, reject;
  const promise = new Promise((a, b) => ((resolve = a), (reject = b)));
  return { promise, resolve, reject };
}

async function launch({ streams } = {}) {
  const page = fakePage({ streams, tasks: {}, imports: {} });
  const fabrum = new Fabrum(page.env);
  await fabrum.load(wasm);
  assert.ok(fabrum.start(480, 200, 1, 0), "the module starts");
  settle(page);
  return { page, fabrum };
}

/** Clicks the button with this label. */
function click(page, fabrum, label) {
  const calls = page.layers[0].ctx.calls.filter((c) => c[0] === "fillText" && c[1] === label);
  assert.ok(calls.length > 0, `a button labeled ${label}`);
  const [, , x, y] = calls.at(-1);
  fabrum.pointer(x + 4, y + 4, 0, 0);
  fabrum.pointer(x + 4, y + 4, 1, 0);
  fabrum.pointer(x + 4, y + 4, 0, 0);
  settle(page);
}

const lines = (page) => page.logs.filter((l) => l.startsWith("svc ")).map((l) => l.slice(4));

const tests = [];
const test = (name, fn) => tests.push([name, fn]);

/** A stream function that the test drives by hand. */
function manual() {
  const calls = [];
  const streams = {
    ticks: (arg, api) => {
      const d = deferred();
      calls.push({ arg: new TextDecoder().decode(arg), api, ...d });
      return d.promise;
    },
  };
  return { calls, streams };
}

/** Runs frames and microtasks until `done()`. */
async function until(page, done, what) {
  for (let n = 0; n < 2000; n++) {
    if (done()) return;
    settle(page);
    await tick();
  }
  assert.fail(`timeout: ${what}`);
}

test("a start sends the name and the argument; items arrive in order, then the end", async () => {
  const { calls, streams } = manual();
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Start");
  await tick();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].arg, "20,100");
  assert.equal(calls[0].api.emit("line 0"), "accepted");
  assert.equal(calls[0].api.emit(new TextEncoder().encode("line 1")), "accepted");
  await tick();
  settle(page);
  calls[0].resolve();
  await tick();
  settle(page);
  assert.deepEqual(lines(page), ["start 20,100", "item line 0", "item line 1", "end count=2 in_order=true"]);
});

test("1,000 items with back pressure arrive in order", async () => {
  const streams = {
    ticks: async (arg, { push }) => {
      for (let i = 0; i < 1000; i++) assert.equal(await push(`line ${i}`), true);
    },
  };
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Burst");
  await until(page, () => lines(page).some((l) => l.startsWith("end ")), "the end");
  assert.equal(lines(page).at(-1), "end count=1000 in_order=true");
  assert.equal(lines(page).filter((l) => l.startsWith("item ")).length, 1000);
});

test("emit says full when the queue is full, and drained() resolves when there is room", async () => {
  const { calls, streams } = manual();
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Burst");
  await tick();
  const { emit, drained } = calls[0].api;
  // the budget of the example is 16 items
  for (let i = 0; i < 16; i++) assert.equal(emit(`line ${i}`), "accepted", `item ${i}`);
  assert.equal(emit("line 16"), "full");
  assert.equal(emit("line 16"), "full", "a refused item is not queued: asking again is fine");
  let resolved = false;
  drained().then(() => (resolved = true));
  await tick();
  assert.equal(resolved, false, "no room before the app took items");
  settle(page);
  await tick();
  assert.equal(resolved, true, "room after a frame");
  for (let i = 16; i < 20; i++) assert.equal(emit(`line ${i}`), "accepted");
  assert.equal(emit("x".repeat(5000)), "too_large");
  calls[0].resolve();
  await until(page, () => lines(page).some((l) => l.startsWith("end ")), "the end");
  assert.equal(lines(page).at(-1), "end count=20 in_order=true");
});

test("cancel aborts the signal; emit says closed and posts nothing", async () => {
  const { calls, streams } = manual();
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Start");
  await tick();
  const { emit, signal, drained } = calls[0].api;
  assert.equal(emit("line 0"), "accepted");
  settle(page);
  assert.equal(signal.aborted, false);
  click(page, fabrum, "Stop");
  await tick();
  assert.equal(signal.aborted, true);
  assert.equal(lines(page).at(-1), "canceled after 1");
  const before = lines(page).length;
  assert.equal(emit("line 1"), "closed");
  await drained();
  calls[0].resolve();
  await tick();
  assert.equal(page.frames.length, 0, "nothing asks for a frame");
  settle(page);
  assert.equal(lines(page).length, before);
});

test("a throw is a failure after the items; an unknown stream is a failure that names it", async () => {
  const streams = {
    ticks: async (arg, { emit }) => {
      emit("line 0");
      throw new Error("connection lost");
    },
  };
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Start");
  await until(page, () => lines(page).some((l) => l.startsWith("failed")), "the failure");
  assert.deepEqual(lines(page).slice(1), ["item line 0", "failed connection lost"]);
  const none = await launch({ streams: {} });
  click(none.page, none.fabrum, "Start");
  await until(none.page, () => lines(none.page).some((l) => l.startsWith("failed")), "the failure");
  assert.equal(lines(none.page).at(-1), 'failed no stream named "ticks"');
});

test("a new start replaces the stream that is out", async () => {
  const { calls, streams } = manual();
  const { page, fabrum } = await launch({ streams });
  click(page, fabrum, "Start");
  await tick();
  click(page, fabrum, "Burst");
  await tick();
  assert.equal(calls.length, 2);
  assert.equal(calls[0].api.signal.aborted, true);
  assert.equal(calls[0].api.emit("late"), "closed");
  assert.equal(calls[1].api.emit("line 0"), "accepted");
});

/** The page side alone, with a fake module: the send path and its limits. */
function fakeHost() {
  const memory = new WebAssembly.Memory({ initial: 1 });
  const items = [];
  const ends = [];
  let answer = 0;
  const host = {
    memory,
    string: (ptr, len) => new TextDecoder().decode(new Uint8Array(memory.buffer, ptr, len)),
    withBytes: (bytes, use) => {
      new Uint8Array(memory.buffer, 1024, bytes.length).set(bytes);
      return use(1024, bytes.length);
    },
    enter: (call) =>
      call({
        fabrum_stream_item: (lo, hi, ptr, len) => {
          items.push(new TextDecoder().decode(new Uint8Array(memory.buffer, ptr, len)));
          return answer;
        },
        fabrum_stream_end: (lo, hi, status, ptr, len) => ends.push([status, new TextDecoder().decode(new Uint8Array(memory.buffer, ptr, len))]),
      }),
  };
  return { host, memory, items, ends, setAnswer: (v) => (answer = v) };
}

test("streamSend bytes reach onInput in order, also when they come before the callback", async () => {
  const { Tasks } = await import(pathToFileURL(path.resolve(path.dirname(scriptPath), "tasks.js")));
  const { host, memory } = fakeHost();
  const received = [];
  let api;
  const ready = deferred();
  const tasks = new Tasks(host, {}, {
    echo: async (arg, a) => {
      api = a;
      await ready.promise;
      a.onInput((bytes) => received.push(new TextDecoder().decode(bytes)));
      // the stream goes on until it is canceled
      await new Promise(() => {});
    },
  });
  const im = tasks.imports();
  const name = new TextEncoder().encode("echo");
  new Uint8Array(memory.buffer, 0, 4).set(name);
  assert.equal(im.stream_start(1, 0, 0, 4, 100, 0, 65536), 1);
  const send = (text) => {
    const bytes = new TextEncoder().encode(text);
    new Uint8Array(memory.buffer, 2048, bytes.length).set(bytes);
    return im.stream_send(1, 0, 2048, bytes.length);
  };
  assert.equal(send("one"), 0);
  assert.equal(send("two"), 0);
  await tick();
  assert.deepEqual(received, [], "no callback yet: the bytes wait");
  ready.resolve();
  await tick();
  assert.equal(send("three"), 0);
  await tick();
  assert.deepEqual(received, ["one", "two", "three"]);
  // a closed stream answers 2
  im.task_cancel(1, 0);
  assert.equal(send("late"), 2);
  assert.equal(api.signal.aborted, false, "the abort comes in a microtask");
  await tick();
  assert.equal(api.signal.aborted, true);
});

test("the input of the page is limited: WouldBlock is answer 1", async () => {
  const { Tasks } = await import(pathToFileURL(path.resolve(path.dirname(scriptPath), "tasks.js")));
  const { host, memory } = fakeHost();
  const tasks = new Tasks(host, {}, { never: () => new Promise(() => {}) });
  const im = tasks.imports();
  new Uint8Array(memory.buffer, 0, 5).set(new TextEncoder().encode("never"));
  assert.equal(im.stream_start(2, 0, 0, 5, 100, 0, 50000), 1);
  assert.equal(im.stream_send(2, 0, 2048, 40000), 0);
  assert.equal(im.stream_send(2, 0, 2048, 40000), 1, "over the budget");
  assert.equal(im.stream_send(2, 0, 2048, 60000), 1, "an input bigger than the budget never fits");
  tasks.dispose();
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log(`ok   ${name}`);
  } catch (error) {
    failed++;
    console.log(`FAIL ${name}\n${error.stack}`);
  }
}
if (failed > 0) process.exit(1);
console.log(`${tests.length} stream tests passed`);
