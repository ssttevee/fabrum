// Runs the fetch example in Node, with a fake page: async imports, the app's
// own imports and posts from JS into the module.
//
//   node test/web/tasks_test.mjs <fabrum.js> <fetch.wasm>
//
// The page's `tasks.fetch` is a fake that the test settles by hand. The
// example's buttons are drawn (no DOM controls), so the test finds a button by
// the position of its label in the drawing calls, and clicks there.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import path from "node:path";

const [, , scriptPath, wasmPath] = process.argv;
assert.ok(scriptPath && wasmPath, "usage: node tasks_test.mjs <fabrum.js> <fetch.wasm>");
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

async function launch({ tasks, imports } = {}) {
  const calls = [];
  const page = fakePage({
    tasks: tasks ?? {
      fetch: (arg, { signal }) => {
        const d = deferred();
        calls.push({ arg: new TextDecoder().decode(arg), signal, ...d });
        return d.promise;
      },
    },
    imports: imports ?? { app: { set_online_handle() {} } },
  });
  const fabrum = new Fabrum(page.env);
  await fabrum.load(wasm);
  assert.ok(fabrum.start(480, 200, 1, 0), "the module starts");
  settle(page);
  return { page, fabrum, calls };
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

test("a start sends the name and the argument, a result comes back as a message", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch data");
  await tick();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].arg, "data.json");
  assert.deepEqual(lines(page), ["loading data.json"]);
  assert.equal(page.frames.length, 0, "no frame runs while the promise is out");
  calls[0].resolve('{"title":"Notes","items":["a","b","c"]}');
  await tick();
  assert.ok(page.frames.length > 0, "the answer asks for a frame");
  settle(page);
  assert.deepEqual(lines(page), ["loading data.json", "ok title=Notes items=3"]);
});

test("bytes are a result, too", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch data");
  await tick();
  calls[0].resolve(new TextEncoder().encode('{"title":"Bytes"}'));
  await tick();
  settle(page);
  assert.equal(lines(page).at(-1), "ok title=Bytes items=0");
});

test("a rejection is a failure with the message of the error", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch missing");
  await tick();
  assert.equal(calls[0].arg, "missing.json");
  calls[0].reject(new Error("HTTP 404"));
  await tick();
  settle(page);
  assert.equal(lines(page).at(-1), "failed HTTP 404");
});

test("a function that throws at once, and a result of a wrong type, are failures", async () => {
  const thrown = await launch({
    tasks: {
      fetch: () => {
        throw new Error("boom");
      },
    },
  });
  click(thrown.page, thrown.fabrum, "Fetch data");
  await tick();
  settle(thrown.page);
  assert.equal(lines(thrown.page).at(-1), "failed boom");
  const wrong = await launch({ tasks: { fetch: async () => 42 } });
  click(wrong.page, wrong.fabrum, "Fetch data");
  await tick();
  settle(wrong.page);
  assert.match(lines(wrong.page).at(-1), /^failed an import must return/);
});

test("an import without a function is a failure that names it", async () => {
  const { page, fabrum } = await launch({ tasks: {} });
  click(page, fabrum, "Fetch data");
  await tick();
  settle(page);
  assert.equal(lines(page).at(-1), 'failed no import named "fetch"');
});

test("cancel aborts the signal, and a late answer posts nothing", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch slowly");
  await tick();
  assert.equal(calls[0].signal.aborted, false);
  click(page, fabrum, "Cancel");
  await tick();
  assert.equal(calls[0].signal.aborted, true);
  assert.equal(lines(page).at(-1), "canceled");
  const before = lines(page).length;
  calls[0].resolve('{"title":"Late"}');
  await tick();
  assert.equal(page.frames.length, 0, "the late answer asks for no frame");
  settle(page);
  assert.equal(lines(page).length, before);
});

test("a new fetch with the same key cancels the one that is out", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch slowly");
  await tick();
  click(page, fabrum, "Fetch data");
  await tick();
  assert.equal(calls.length, 2);
  assert.equal(calls[0].signal.aborted, true);
  assert.equal(calls[1].signal.aborted, false);
  calls[0].resolve('{"title":"Old"}');
  calls[1].resolve('{"title":"New"}');
  await tick();
  settle(page);
  assert.equal(lines(page).filter((l) => l.startsWith("ok")).join(), "ok title=New items=0");
});

test("the app's own import is called, and the page posts to the handler it gets", async () => {
  const seen = [];
  let host;
  const { page, fabrum, calls } = await launch({
    imports: {
      app: (fabrum) => {
        host = fabrum;
        return { set_online_handle: (handle) => seen.push(handle) };
      },
    },
  });
  assert.equal(host, fabrum, "a function gets the host");
  assert.equal(seen.length, 0, "the app registers at its first message");
  click(page, fabrum, "Fetch data");
  await tick();
  assert.equal(seen.length, 1);
  assert.ok(seen[0] > 0);
  assert.equal(fabrum.post(seen[0], "offline"), true);
  settle(page);
  assert.equal(lines(page).at(-1), "network offline");
  assert.equal(fabrum.post(seen[0], "online"), true);
  settle(page);
  assert.equal(lines(page).at(-1), "network online");
  assert.equal(fabrum.post(seen[0] + 0x10000, "x"), false, "a number of another generation is dead");
  assert.equal(fabrum.post(0, "x"), false);
  calls[0]?.resolve("{}");
});

test("a page can not replace the framework's import module", async () => {
  const page = fakePage({ imports: { fabrum: {} } });
  const fabrum = new Fabrum(page.env);
  await assert.rejects(() => fabrum.load(wasm), /belongs to the framework/);
});

test("dispose aborts the imports that are out and stops answers", async () => {
  const { page, fabrum, calls } = await launch();
  click(page, fabrum, "Fetch data");
  await tick();
  fabrum.dispose();
  assert.equal(calls[0].signal.aborted, true);
  calls[0].resolve('{"title":"Late"}');
  await tick();
  assert.equal(lines(page).filter((l) => l.startsWith("ok")).length, 0);
});

let failed = 0;
for (const [name, fn] of tests) {
  try {
    await fn();
    console.log(`ok - ${name}`);
  } catch (error) {
    failed += 1;
    console.log(`not ok - ${name}\n${error.stack}`);
  }
}
if (failed > 0) process.exit(1);
