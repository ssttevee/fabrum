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

/** Bytes of a string or of a buffer. */
export function toBytes(value, encoder = new TextEncoder()) {
  if (value === undefined || value === null) return new Uint8Array(0);
  if (typeof value === "string") return encoder.encode(value);
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  throw new TypeError("an import must return a string or bytes");
}

export class Tasks {
  /** `fabrum` is the `Fabrum` host. `handlers` is `options.tasks`. */
  constructor(fabrum, handlers = {}) {
    this.fabrum = fabrum;
    this.handlers = handlers;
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
        this.start(idHi * 4294967296 + idLo, idLo, idHi, name, arg);
        return 1;
      },
      task_cancel: (idLo, idHi) => this.cancel(idHi * 4294967296 + idLo),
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

  /** Drops an import: aborts its signal (in a microtask) and forgets it. */
  cancel(key) {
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
