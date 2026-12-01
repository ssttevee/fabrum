// Async imports, and calls from the app's JS code into the module.
//
// `Tasks` is the page side of `Update.runImport` (see interop.zig). The module
// calls `task_start(id, name, arg)`. This class runs the function that the app
// gave for that name in `options.tasks`:
//
//   start("./app.wasm", { tasks: { fetch: async (arg, { signal, name }) => ... } })
//
// `arg` is a `Uint8Array` (a copy). The function may return a promise. A string,
// a `Uint8Array`, an `ArrayBuffer` or any typed array is a result, and
// `undefined` is an empty result. A throw or a rejection is a failure whose
// message is the error's message. `signal` is an `AbortSignal` that aborts
// when the app cancels the import. A canceled import never answers.
//
// The answer goes into the module with `fabrum_task_done`, from a microtask and
// never from inside a call of the module.
//
// Streams (`Update.runStream`) are the same with many answers. The functions
// are `options.streams`:
//
//   start("./app.wasm", { streams: { ticks: async (arg, { signal, emit, push, drained, onInput }) => ... } })
//
// - `emit(value)` offers one item (a string or bytes) and returns at once:
//   "accepted", "full" (the queue is full: the item is NOT queued), "closed"
//   (the stream ended or the app canceled it: stop) or "too_large".
// - `drained()` is a promise that settles when the queue may have room again,
//   or when the stream is closed. A source that can pause calls `emit`; on
//   "full" it keeps the item, awaits `drained()` and tries again.
// - `push(value)` does that loop. It resolves to false when the stream is closed.
//   A source that can not pause (a WebSocket) calls `emit` and counts or drops
//   what is refused, or fails the stream.
// - `onInput(callback)` gets the bytes that the app sends with
//   `Update.streamSend`, in order, each in a microtask. Bytes that arrive
//   before the callback is set wait, up to the input budget of the stream
//   (`StreamBudget.input_bytes`); more gives `error.WouldBlock` to the app.
// - The returned promise ends the stream when it is fulfilled. A throw or a
//   rejection fails it. Nothing is posted after a cancel.

/** Bytes of a string or of a buffer. */
export function toBytes(value, encoder = new TextEncoder()) {
  if (value === undefined || value === null) return new Uint8Array(0);
  if (typeof value === "string") return encoder.encode(value);
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  throw new TypeError("an import must return a string or bytes");
}

const STREAM_STATUS = ["accepted", "full", "closed", "too_large"];
const STREAM_INPUT_LIMIT = 64 * 1024;

export class Tasks {
  /** `fabrum` is the `Fabrum` host. `handlers` is `options.tasks`. */
  constructor(fabrum, handlers = {}, streams = {}) {
    this.fabrum = fabrum;
    this.handlers = handlers;
    this.streamHandlers = streams ?? {};
    /** The open streams, by ID. */
    this.streams = new Map();
    this.active = new Map();
    this.disposed = false;
    this.encoder = new TextEncoder();
  }

  /** The imports of the `fabrum` namespace that belong to this class. */
  imports() {
    return {
      task_start: (idLo, idHi, namePtr, nameLen, argPtr, argLen) => {
        if (this.disposed) return 0;
        const name = this.fabrum.string(namePtr, nameLen);
        // the module's memory can move: copy now
        const arg = new Uint8Array(this.fabrum.memory.buffer, argPtr, argLen).slice();
        this.start(`${idHi}:${idLo}`, idLo, idHi, name, arg);
        return 1;
      },
      task_cancel: (idLo, idHi) => this.cancel(`${idHi}:${idLo}`),
      stream_start: (idLo, idHi, namePtr, nameLen, argPtr, argLen, inputLimit) => {
        if (this.disposed) return 0;
        const name = this.fabrum.string(namePtr, nameLen);
        const arg = new Uint8Array(this.fabrum.memory.buffer, argPtr, argLen).slice();
        this.startStream(`${idHi}:${idLo}`, idLo, idHi, name, arg, inputLimit);
        return 1;
      },
      stream_send: (idLo, idHi, ptr, len) => {
        const stream = this.streams.get(`${idHi}:${idLo}`);
        if (!stream || stream.closed) return 2;
        return this.sendStream(stream, new Uint8Array(this.fabrum.memory.buffer, ptr, len).slice());
      },
      stream_ready: (idLo, idHi) => this.streams.get(`${idHi}:${idLo}`)?.wake(),
    };
  }

  start(key, idLo, idHi, name, arg) {
    const controller = new AbortController();
    this.active.set(key, controller);
    // a microtask, so that the function never runs inside the module's call
    Promise.resolve()
      .then(() => {
        const handler = this.handlers[name];
        if (typeof handler !== "function") throw new Error(`no import named "${name}"`);
        return handler(arg, { signal: controller.signal, name });
      })
      .then(
        (value) => this.settle(key, idLo, idHi, 0, toBytes(value, this.encoder)),
        (error) => this.settle(key, idLo, idHi, 1, this.encoder.encode(String(error?.message ?? error))),
      )
      .catch((error) => {
        // a result of a wrong type, or a module that can not take the answer
        this.settle(key, idLo, idHi, 1, this.encoder.encode(String(error?.message ?? error)));
      });
  }

  startStream(key, idLo, idHi, name, arg, inputLimit = STREAM_INPUT_LIMIT) {
    const controller = new AbortController();
    const stream = {
      controller,
      closed: false,
      inputLimit,
      waiters: [],
      onInput: null,
      pending: [],
      pendingBytes: 0,
      wake() {
        const waiters = stream.waiters;
        stream.waiters = [];
        for (const resolve of waiters) resolve();
      },
    };
    this.streams.set(key, stream);
    const offer = (value) => {
      if (stream.closed || this.disposed) return "closed";
      const bytes = toBytes(value, this.encoder);
      const code = this.fabrum.withBytes(bytes, (ptr, len) => this.fabrum.enter((x) => x.fabrum_stream_item(idLo, idHi, ptr, len)));
      if (code === 2) this.closeStream(key);
      return STREAM_STATUS[code] ?? "closed";
    };
    const drained = () => (stream.closed ? Promise.resolve() : new Promise((resolve) => stream.waiters.push(resolve)));
    const push = async (value) => {
      for (;;) {
        const status = offer(value);
        if (status === "accepted") return true;
        if (status !== "full") return false;
        await drained();
      }
    };
    const onInput = (callback) => {
      stream.onInput = callback;
      this.flushInput(stream);
    };
    // a microtask, so that the function never runs inside the module's call
    Promise.resolve()
      .then(() => {
        const handler = this.streamHandlers[name];
        if (typeof handler !== "function") throw new Error(`no stream named "${name}"`);
        return handler(arg, { signal: controller.signal, name, emit: offer, push, drained, onInput });
      })
      .then(
        () => this.endStream(key, idLo, idHi, 0, new Uint8Array(0)),
        (error) => this.endStream(key, idLo, idHi, 1, this.encoder.encode(String(error?.message ?? error))),
      )
      .catch((error) => this.endStream(key, idLo, idHi, 1, this.encoder.encode(String(error?.message ?? error))));
  }

  /** Bytes from the app into the stream (inside a call of the module: deliver later). */
  sendStream(stream, bytes) {
    // the limit is the budget of the stream: bigger input never fits
    if (bytes.length > stream.inputLimit || stream.pendingBytes + bytes.length > stream.inputLimit) return 1;
    stream.pending.push(bytes);
    stream.pendingBytes += bytes.length;
    queueMicrotask(() => this.flushInput(stream));
    return 0;
  }

  flushInput(stream) {
    while (stream.onInput && stream.pending.length > 0 && !stream.closed) {
      const bytes = stream.pending.shift();
      stream.pendingBytes -= bytes.length;
      try {
        stream.onInput(bytes);
      } catch (error) {
        console.error(error);
      }
    }
  }

  /** The stream is over for the page: later calls answer "closed". */
  closeStream(key) {
    const stream = this.streams.get(key);
    if (!stream) return undefined;
    this.streams.delete(key);
    stream.closed = true;
    stream.pending.length = 0;
    stream.wake();
    return stream;
  }

  endStream(key, idLo, idHi, status, bytes) {
    // canceled, closed by the module or disposed: nothing is posted
    if (!this.closeStream(key) || this.disposed) return;
    this.fabrum.withBytes(bytes, (ptr, len) => this.fabrum.enter((x) => x.fabrum_stream_end(idLo, idHi, status, ptr, len)));
  }

  /** Drops an import or a stream: aborts its signal (in a microtask) and forgets it. */
  cancel(key) {
    const stream = this.closeStream(key);
    if (stream) {
      queueMicrotask(() => stream.controller.abort());
      return;
    }
    const controller = this.active.get(key);
    if (!controller) return;
    this.active.delete(key);
    queueMicrotask(() => controller.abort());
  }

  settle(key, idLo, idHi, status, bytes) {
    // canceled, answered or disposed: nothing is posted
    if (!this.active.delete(key) || this.disposed) return;
    this.fabrum.withBytes(bytes, (ptr, len) => this.fabrum.enter((x) => x.fabrum_task_done(idLo, idHi, status, ptr, len)));
  }

  /** Aborts every import and stops answering. */
  dispose() {
    this.disposed = true;
    for (const controller of this.active.values()) controller.abort();
    this.active.clear();
    for (const stream of this.streams.values()) {
      stream.closed = true;
      stream.wake();
      stream.controller.abort();
    }
    this.streams.clear();
  }
}

/**
 * Merges the app's own imports (`options.imports`) with the framework's. Each
 * key is a module name (`app` in `extern "app" fn ...`); a value is an
 * object of functions, or a function that gets the `Fabrum` host and returns
 * that object. The name `fabrum` is the framework's.
 */
export function mergeImports(fabrum, appImports = {}) {
  const merged = {};
  for (const [name, value] of Object.entries(appImports)) {
    if (name === "fabrum") throw new Error('fabrum: the import module "fabrum" belongs to the framework');
    merged[name] = typeof value === "function" ? value(fabrum) : value;
  }
  return merged;
}
