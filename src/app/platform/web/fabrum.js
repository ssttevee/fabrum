// fabrum.js: the page side of fabrum's web platform.
//
// An ES module without dependencies. It loads an app's wasm module, runs
// frames on requestAnimationFrame only when one is due, draws the command
// buffers of the canvas layers, measures text with the browser and forwards
// input. The app page calls `start`:
//
//   import { start } from "./fabrum.js";
//   start("./app.wasm", { element: document.getElementById("app") });
//
// The module has two parts. `Fabrum` knows nothing of the DOM: it takes an
// `env` object for the clock, the canvases and the timers, so a test can run
// the wasm module in Node with a fake page. `start` is the DOM binding.
//
// The boundary with the wasm module (see src/app/platform/web.zig):
//   - imports, namespace "fabrum": now, random, log, request_frame,
//     set_cursor, set_background, measure_text, draw
//   - exports "fabrum_*": start, resize, invalidate, frame, next_frame,
//     frame_count, pointer, pointer_cancel, wheel, key, text, focus_move,
//     scratch, alloc, free
//   - native controls (DOM elements, see controls.js): imports native_create,
//     native_update, native_destroy, native_set_frame, native_set_content_size,
//     native_scroll_to, native_measure, native_set_value, native_composing, native_can_focus,
//     native_focus, native_present, native_theme; exports native_event, layer_hits
// Memory can grow in any call, so no view of it is kept across calls.

import { Controls, Reader } from "./controls.js";
import { A11yMirror, ACTIONS, exitFocus, readBatch } from "./a11y.js";
import { Services } from "./services.js";
import { Tasks, mergeImports } from "./tasks.js";
import { InlineText, watchViewport } from "./input.js";

export { Controls, EVENTS } from "./controls.js";
export { A11yMirror, ACTIONS, exitFocus, readBatch } from "./a11y.js";

const MAGIC = 0x32524246;
const VERSION = 1;

const OP_RECT = 1;
const OP_BORDER = 2;
const OP_TEXT = 3;
const OP_CLIP_START = 4;
const OP_CLIP_END = 5;

/** Flags of `fabrum_start`: what the device is. */
export const FLAGS = { coarsePointer: 1, reducedMotion: 2, dark: 4, apple: 8, nativeControls: 16, inlineText: 32, accessibility: 64 };

/** Bits of the modifier argument of input calls. */
export const MODIFIERS = { shift: 1, control: 2, alt: 4, super: 8, capsLock: 16 };

const CURSORS = ["default", "pointer", "text"];
const LOG_METHODS = ["error", "warn", "info", "debug"];

/**
 * A fabrum app in a wasm module, driven by a page.
 *
 * `env`:
 *   now()                      milliseconds, monotonic; the time base of requestAnimationFrame
 *   random(bytes)              fills a Uint8Array with random values
 *   log(level, text)           level 0 error, 1 warn, 2 info, 3 debug
 *   createMeasureContext()     a 2D context (`font`, `measureText`) for text measure
 *   createLayer(index)         { ctx, resize(width, height, dpr) } for a canvas layer; with DOM
 *                              controls also `canvas` and `place(extent)` (see controls.js)
 *   requestAnimationFrame(cb), cancelAnimationFrame(id), setTimeout(cb, ms), clearTimeout(id)
 *   setCursor(name)            optional
 *   setBackground(css)         optional: the color behind the layers
 */
export class Fabrum {
  constructor(env) {
    this.env = env;
    this.exports = null;
    this.memory = null;
    this.layers = [];
    this.width = 0;
    this.height = 0;
    this.dpr = 1;
    this.rafId = null;
    this.timerId = null;
    this.depth = 0;
    this.decoder = new TextDecoder();
    this.encoder = new TextEncoder();
    this.metrics = new Map();
    this.colors = new Map();
    this.measureContext = null;
    this.measureFont = null;
    /** The DOM controls (a `Controls`), or null: widgets are then drawn. */
    this.controls = null;
    /** The accessibility mirror (an `A11yMirror`), or null: drawn content is not exposed. */
    this.a11y = null;
    /** Frames that the page ran: a page without work runs none. */
    this.framesRun = 0;
    /** Async imports (`Update.runImport`): the functions are `env.tasks`. */
    this.tasks = new Tasks(this, env.tasks, env.streams);
    /** The hidden text input of drawn text editors (an `InlineText`, see input.js), or null. */
    this.input = null;
  }

  /** Instantiates the module from a URL, a Response, or bytes. */
  async load(source) {
    // the app's own imports come first: the framework's namespace can not be replaced
    const imports = { ...mergeImports(this, this.env.imports), fabrum: this.imports() };
    let result;
    if (typeof source === "string" || source instanceof URL) source = fetch(source);
    source = await source;
    if (typeof Response !== "undefined" && source instanceof Response) {
      if (typeof WebAssembly.instantiateStreaming === "function" && source.headers.get("content-type") === "application/wasm") {
        result = await WebAssembly.instantiateStreaming(source, imports);
      } else {
        // a server without the wasm media type, or a browser without streaming
        result = await WebAssembly.instantiate(await source.arrayBuffer(), imports);
      }
    } else {
      result = await WebAssembly.instantiate(source, imports);
    }
    const instance = result.instance ?? result;
    this.exports = instance.exports;
    this.memory = this.exports.memory;
    return this;
  }

  imports() {
    const env = this.env;
    return {
      now: () => env.now(),
      random: (ptr, len) => env.random(new Uint8Array(this.memory.buffer, ptr, len)),
      log: (level, ptr, len) => env.log(level, this.string(ptr, len)),
      request_frame: () => {
        // the call that asked is still running: `enter` schedules after it
        this.wake = true;
      },
      set_cursor: (kind) => env.setCursor?.(CURSORS[kind] ?? "default"),
      set_background: (rgba) => env.setBackground?.(this.color(rgba)),
      measure_text: (textPtr, textLen, fontPtr, fontLen, letterSpacing, out) => {
        const [width, height] = this.measure(this.string(textPtr, textLen), this.string(fontPtr, fontLen), letterSpacing);
        const view = new DataView(this.memory.buffer);
        view.setFloat32(out, width, true);
        view.setFloat32(out + 4, height, true);
      },
      a11y_update: (ptr, len) => this.a11y?.apply(readBatch(new DataView(this.memory.buffer, ptr, len), this.decoder)),
      draw: (layer, ptr, len, offsetX, offsetY) => this.draw(layer, new DataView(this.memory.buffer, ptr, len), offsetX, offsetY),
      ...this.nativeImports(),
      ...this.serviceImports(),
      ...this.tasks.imports(),
    };
  }

  // ---- services (see services.js) ----
  // `env.services` is optional: a page without it (a test in Node) answers
  // every request with "unsupported".

  serviceImports() {
    const env = this.env;
    return {
      service: (kind, id, ptr, len) => env.services?.request(kind, id, this.string(ptr, len)) ?? 0,
      location_get: (ptr, cap) => {
        const bytes = this.encoder.encode(env.services?.location() ?? "");
        if (bytes.length <= cap) new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
        return bytes.length;
      },
      location_set: (mode, ptr, len) => (env.services ? env.services.setLocation(mode, this.string(ptr, len)) : 1),
    };
  }

  /** The imports of the DOM controls. The module calls them only when `controls` is set. */
  nativeImports() {
    const reader = (ptr, len) => new Reader(new DataView(this.memory.buffer, ptr, len), this.decoder);
    const c = () => this.controls;
    return {
      native_create: (idLo, idHi, specPtr, specLen, valuePtr, valueLen, parent) =>
        c().create(idLo, idHi, reader(specPtr, specLen).spec(), reader(valuePtr, valueLen).value(), parent),
      native_update: (handle, ptr, len) => c().update(handle, reader(ptr, len).spec()),
      native_destroy: (handle) => c().destroy(handle),
      native_set_frame: (handle, x, y, w, h) => c().setFrame(handle, x, y, w, h),
      native_set_content_size: (handle, w, h) => c().setContentSize(handle, w, h),
      native_scroll_to: (handle, x, y) => c().scrollTo(handle, x, y),
      native_measure: (handle, maxWidth, maxHeight, out) => {
        const [w, h] = c().measure(handle, maxWidth, maxHeight);
        const view = new DataView(this.memory.buffer);
        view.setFloat32(out, w, true);
        view.setFloat32(out + 4, h, true);
      },
      native_set_value: (handle, ptr, len) => c().setValue(handle, reader(ptr, len).value()),
      native_composing: (handle) => (c().composing(handle) ? 1 : 0),
      native_can_focus: (handle) => (c().canFocus(handle) ? 1 : 0),
      native_focus: (kind, handle) => c().focus(kind, handle),
      native_present: (ptr, len) => (c().present(reader(ptr, len).scene()) ? 1 : 0),
      native_theme: (out) => {
        const t = c().theme();
        const view = new DataView(this.memory.buffer);
        t.colors.forEach((color, i) => view.setUint32(out + 4 * i, color, true));
        view.setFloat32(out + 28, t.fontSize, true);
        view.setFloat32(out + 32, t.controlHeight, true);
        view.setUint32(out + 36, t.flags, true);
      },
    };
  }

  string(ptr, len) {
    return this.decoder.decode(new Uint8Array(this.memory.buffer, ptr, len));
  }

  // ---- text measure ----

  /** Ascent and descent of a CSS font, from the browser. Cached by font. */
  fontMetrics(font) {
    let m = this.metrics.get(font);
    if (m) return m;
    const probe = this.measureContext.measureText("Hg");
    let { fontBoundingBoxAscent: ascent, fontBoundingBoxDescent: descent } = probe;
    if (!(ascent >= 0) || !(descent >= 0)) {
      // a browser without font bounding boxes: guess from the size
      const size = Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 16);
      ascent = size * 0.95;
      descent = size * 0.25;
    }
    m = { ascent, descent };
    if (this.metrics.size > 256) this.metrics.clear();
    this.metrics.set(font, m);
    return m;
  }

  useMeasureFont(font) {
    if (!this.measureContext) this.measureContext = this.env.createMeasureContext();
    if (this.measureFont !== font) {
      this.measureContext.font = font;
      this.measureFont = font;
    }
  }

  /** The width and height of `text`, in CSS pixels, in `font`. */
  measure(text, font, letterSpacing) {
    this.useMeasureFont(font);
    const { ascent, descent } = this.fontMetrics(font);
    let width = 0;
    let lines = 0;
    for (const line of text.split("\n")) {
      lines += 1;
      let w = this.measureContext.measureText(line).width;
      if (letterSpacing) w += letterSpacing * [...line].length;
      if (w > width) width = w;
    }
    return [width, lines * (ascent + descent)];
  }

  // ---- drawing ----

  color(rgba) {
    let css = this.colors.get(rgba);
    if (css === undefined) {
      const a = (rgba >>> 24) / 255;
      css = `rgba(${rgba & 255},${(rgba >>> 8) & 255},${(rgba >>> 16) & 255},${a})`;
      if (this.colors.size > 512) this.colors.clear();
      this.colors.set(rgba, css);
    }
    return css;
  }

  layer(index) {
    let layer = this.layers[index];
    if (!layer) {
      layer = this.env.createLayer(index);
      layer.resize(this.width, this.height, this.dpr);
      this.layers[index] = layer;
    }
    return layer;
  }

  /**
   * Draws one command buffer (see src/render/canvas2d/encode.zig) into a
   * layer. The commands move by minus (`offsetX`, `offsetY`), the top left of
   * the layer's view in their coordinates. The damage regions are in the view.
   */
  draw(index, view, offsetX = 0, offsetY = 0) {
    if (view.byteLength < 16 || view.getUint32(0, true) !== MAGIC || view.getUint32(4, true) !== VERSION) {
      this.env.log(0, "fabrum: a command buffer has a wrong header");
      return;
    }
    const layer = this.layer(index);
    const targets = layer.targets?.() ?? [{ ctx: layer.ctx, x: 0, y: 0, w: layer.extent?.[0] ?? this.width, h: layer.extent?.[1] ?? this.height }];
    for (const target of targets) this.drawTarget(view, target, offsetX, offsetY);
  }

  /**
   * Draws the buffer into one canvas of a layer: the whole canvas of a layer
   * of the host, or a tile of a long container's layer. `target` is the
   * canvas's 2D context and its box in the layer's view (CSS pixels).
   */
  drawTarget(view, { ctx, x: tileX, y: tileY, w: layerWidth, h: layerHeight }, offsetX, offsetY) {
    const dpr = this.dpr;
    let at = 8;
    const u32 = () => {
      const v = view.getUint32(at, true);
      at += 4;
      return v;
    };
    const f32 = () => {
      const v = view.getFloat32(at, true);
      at += 4;
      return v;
    };
    const str = () => {
      const len = u32();
      const s = this.decoder.decode(new Uint8Array(view.buffer, view.byteOffset + at, len));
      at += (len + 3) & ~3;
      return s;
    };

    const damageCount = u32();
    // regions are whole points; widen them to whole device pixels, so that no
    // edge of a clip falls inside a pixel and leaves a seam
    const regions = [];
    for (let i = 0; i < damageCount; i++) {
      const x = f32(), y = f32(), w = f32(), h = f32();
      const x0 = Math.floor(x * dpr) / dpr, y0 = Math.floor(y * dpr) / dpr;
      const x1 = Math.ceil((x + w) * dpr) / dpr, y1 = Math.ceil((y + h) * dpr) / dpr;
      regions.push([x0, y0, x1 - x0, y1 - y0]);
    }
    // a tile that no damage region touches keeps its pixels
    if (damageCount > 0 && !regions.some(([x, y, w, h]) => x < tileX + layerWidth && tileX < x + w && y < tileY + layerHeight && tileY < y + h)) return;
    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0 - tileX * dpr, 0 - tileY * dpr);
    if (damageCount > 0) {
      ctx.beginPath();
      for (const r of regions) ctx.rect(...r);
      ctx.clip();
      for (const r of regions) ctx.clearRect(...r);
    } else {
      ctx.clearRect(tileX, tileY, layerWidth, layerHeight);
    }
    if (offsetX || offsetY) ctx.translate(-offsetX, -offsetY);

    const count = u32();
    let clips = 0;
    for (let i = 0; i < count; i++) {
      const op = u32();
      switch (op) {
        case OP_RECT: {
          const x = f32(), y = f32(), w = f32(), h = f32();
          const color = u32();
          const tl = f32(), tr = f32(), br = f32(), bl = f32();
          ctx.fillStyle = this.color(color);
          if (tl || tr || br || bl) {
            roundedRect(ctx, x, y, w, h, tl, tr, br, bl);
            ctx.fill();
          } else {
            ctx.fillRect(x, y, w, h);
          }
          break;
        }
        case OP_BORDER: {
          const x = f32(), y = f32(), w = f32(), h = f32();
          const color = u32();
          const left = f32(), top = f32(), right = f32(), bottom = f32();
          const tl = f32(), tr = f32(), br = f32(), bl = f32();
          this.drawBorder(ctx, x, y, w, h, this.color(color), left, top, right, bottom, tl, tr, br, bl);
          break;
        }
        case OP_TEXT: {
          const x = f32(), y = f32();
          const color = u32();
          const letterSpacing = f32();
          const font = str();
          const text = str();
          this.drawText(ctx, x, y, this.color(color), letterSpacing, font, text);
          break;
        }
        case OP_CLIP_START: {
          const x = f32(), y = f32(), w = f32(), h = f32();
          const flags = u32();
          ctx.save();
          clips += 1;
          const big = 1e7;
          const cx = flags & 1 ? x : -big;
          const cy = flags & 2 ? y : -big;
          ctx.beginPath();
          ctx.rect(cx, cy, flags & 1 ? w : 2 * big, flags & 2 ? h : 2 * big);
          ctx.clip();
          break;
        }
        case OP_CLIP_END:
          if (clips > 0) {
            ctx.restore();
            clips -= 1;
          }
          break;
        default:
          this.env.log(0, `fabrum: unknown command ${op} in a command buffer`);
          i = count;
      }
    }
    while (clips-- > 0) ctx.restore();
    ctx.restore();
  }

  drawBorder(ctx, x, y, w, h, color, left, top, right, bottom, tl, tr, br, bl) {
    if (!(left || top || right || bottom)) return;
    if (left === right && left === top && left === bottom) {
      // one width: a stroke inside the box, with the radii taken in by half of it
      const half = left / 2;
      ctx.strokeStyle = color;
      ctx.lineWidth = left;
      const r = (v) => Math.max(0, v - half);
      if (tl || tr || br || bl) {
        roundedRect(ctx, x + half, y + half, w - left, h - left, r(tl), r(tr), r(br), r(bl));
        ctx.stroke();
      } else {
        ctx.strokeRect(x + half, y + half, w - left, h - left);
      }
    } else {
      // four rectangles that do not overlap, so a translucent color is drawn once
      ctx.fillStyle = color;
      const middle = Math.max(0, h - top - bottom);
      if (top > 0) ctx.fillRect(x, y, w, top);
      if (bottom > 0) ctx.fillRect(x, y + h - bottom, w, bottom);
      if (left > 0) ctx.fillRect(x, y + top, left, middle);
      if (right > 0) ctx.fillRect(x + w - right, y + top, right, middle);
    }
  }

  drawText(ctx, x, y, color, letterSpacing, font, text) {
    // the measure and the drawing share the font, so the metrics are the browser's
    this.useMeasureFont(font);
    const { ascent } = this.fontMetrics(font);
    ctx.font = font;
    ctx.fillStyle = color;
    ctx.textBaseline = "alphabetic";
    ctx.textAlign = "left";
    const hasSpacing = "letterSpacing" in ctx;
    if (hasSpacing) ctx.letterSpacing = `${letterSpacing}px`;
    if (letterSpacing && !hasSpacing) {
      // no letterSpacing property: place each character
      let cx = x;
      for (const ch of text) {
        ctx.fillText(ch, cx, y + ascent);
        cx += ctx.measureText(ch).width + letterSpacing;
      }
    } else {
      ctx.fillText(text, x, y + ascent);
    }
  }

  // ---- calls into the module ----

  /** Runs a call into the module, and schedules the next frame after the outermost call. */
  enter(call) {
    this.depth += 1;
    try {
      return call(this.exports);
    } finally {
      this.depth -= 1;
      if (this.depth === 0) this.schedule();
    }
  }

  /**
   * Copies `data` (a string or bytes) into the module's memory, calls
   * `use(ptr, len)`, and frees the copy. Returns what `use` returns.
   * For the app's own imports: never keep `ptr` after `use` returns.
   */
  withBytes(data, use) {
    // copy first: a view into the module's memory is lost when `fabrum_alloc` grows it
    const bytes = typeof data === "string" ? this.encoder.encode(data) : new Uint8Array(data.buffer ?? data, data.byteOffset ?? 0, data.byteLength).slice();
    const size = bytes.length || 1;
    const ptr = this.exports.fabrum_alloc(size);
    if (!ptr) throw new Error("fabrum: the module is out of memory");
    try {
      // the memory can have grown in the call: look at the buffer again
      new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
      return use(ptr, bytes.length);
    } finally {
      this.exports.fabrum_free(ptr, size);
    }
  }

  /**
   * Posts a string or bytes to a handler that the app registered with
   * `interop.onPost`. Returns false for a number that is not live. A frame
   * runs afterwards. Call it from a callback of the page, not from inside
   * an import.
   */
  post(handle, data) {
    return this.withBytes(data, (ptr, len) => this.enter((x) => x.fabrum_post(handle, ptr, len))) !== 0;
  }

  /** Starts the app. Sizes are CSS pixels. Returns false if the module failed to start. */
  start(width, height, dpr, flags) {
    this.width = width;
    this.height = height;
    this.dpr = dpr;
    for (const layer of this.layers) layer?.resize(width, height, dpr);
    if (this.controls) flags |= FLAGS.nativeControls;
    if (this.a11y) flags |= FLAGS.accessibility;
    return this.enter((x) => x.fabrum_start(width, height, flags)) === 0;
  }

  /** The viewport has a new size, or the device a new pixel ratio. */
  resize(width, height, dpr) {
    const changed = width !== this.width || height !== this.height || dpr !== this.dpr;
    if (!changed) return;
    this.width = width;
    this.height = height;
    this.dpr = dpr;
    // setting a canvas size clears it, so the whole layer is drawn again
    for (const layer of this.layers) layer?.resize(width, height, dpr);
    this.enter((x) => {
      x.fabrum_resize(width, height);
      x.fabrum_invalidate();
    });
  }

  pointer(x, y, buttons, modifiers, longPress = false) {
    return this.enter((e) => e.fabrum_pointer(x, y, buttons, modifiers, longPress ? 1 : 0)) !== 0;
  }

  pointerCancel() {
    this.enter((e) => e.fabrum_pointer_cancel());
  }

  /** A scroll by (dx, dy) CSS pixels; positive is right and down. */
  wheel(x, y, dx, dy, buttons, modifiers) {
    return this.enter((e) => e.fabrum_wheel(x, y, dx, dy, buttons, modifiers)) !== 0;
  }

  /** A key event. `phase` is 0 press, 1 repeat, 2 release. Returns whether the app took it. */
  key(phase, modifiers, key, code) {
    const scratch = this.exports.fabrum_scratch();
    const keyBytes = this.encoder.encode(key);
    const codeBytes = this.encoder.encode(code);
    if (keyBytes.length + codeBytes.length > 256) return false;
    const bytes = new Uint8Array(this.memory.buffer, scratch, 256);
    bytes.set(keyBytes, 0);
    bytes.set(codeBytes, keyBytes.length);
    return this.enter((e) => e.fabrum_key(phase, modifiers, keyBytes.length, codeBytes.length)) !== 0;
  }

  /** Text committed without keys, such as the result of an input method. */
  text(string) {
    const bytes = this.encoder.encode(string);
    const ptr = this.exports.fabrum_alloc(bytes.length);
    if (!ptr) return false;
    new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
    try {
      return this.enter((e) => e.fabrum_text(ptr, bytes.length)) !== 0;
    } finally {
      this.exports.fabrum_free(ptr, bytes.length);
    }
  }

  /**
   * What the user did to the hidden text input of the focused drawn editor
   * (see input.js and `TextEdit` in web.zig): `kind` is 0 commit, 1 pre-edit,
   * 2 replace, 3 select, 4 command.
   */
  textEdit(kind, a, b, string) {
    const bytes = this.encoder.encode(string);
    const ptr = this.exports.fabrum_alloc(bytes.length || 1);
    if (!ptr) return false;
    new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
    try {
      return this.enter((e) => e.fabrum_text_edit(kind, a, b, ptr, bytes.length)) !== 0;
    } finally {
      this.exports.fabrum_free(ptr, bytes.length || 1);
    }
  }

  /** The insets of the window that something else covers, in CSS pixels. */
  setSafeArea(top, right, bottom, left) {
    if (!this.exports?.fabrum_safe_area) return;
    this.enter((e) => e.fabrum_safe_area(top, right, bottom, left));
  }

  focusMove(forward) {
    this.enter((e) => e.fabrum_focus_move(forward ? 1 : 0));
  }

  /**
   * Does `action` (see `ACTIONS`) on the accessibility node with ID `idLo | idHi << 32`, as
   * assistive technology asks. Returns whether the node did it.
   */
  a11yAction(idLo, idHi, action, argument = 0) {
    return this.enter((e) => e.fabrum_a11y_action(idLo, idHi, action, argument)) !== 0;
  }

  /** Takes drawn focus away: Tab left the app. */
  blurFocus() {
    this.enter((e) => e.fabrum_blur());
  }

  /** Asks for the whole accessibility tree in the next frame. */
  resyncAccessibility() {
    this.enter((e) => e.fabrum_a11y_resync());
  }

  /** Whether Tab (forward) or Shift-Tab would wrap around the focus chain. */
  focusWraps(forward) {
    return this.exports.fabrum_focus_wraps(forward ? 1 : 0) !== 0;
  }

  /**
   * Reports what the user did to a DOM control (ID in two halves): see
   * `EVENTS`. `string` is the text of a text event.
   */
  nativeEvent(idLo, idHi, kind, a = 0, b = 0, string = null) {
    if (string === null) return this.enter((e) => e.fabrum_native_event(idLo, idHi, kind, a, b, e.fabrum_scratch(), 0)) !== 0;
    const bytes = this.encoder.encode(string);
    const ptr = this.exports.fabrum_alloc(bytes.length || 1);
    if (!ptr) return false;
    new Uint8Array(this.memory.buffer, ptr, bytes.length).set(bytes);
    try {
      return this.enter((e) => e.fabrum_native_event(idLo, idHi, kind, a, b, ptr, bytes.length)) !== 0;
    } finally {
      this.exports.fabrum_free(ptr, bytes.length || 1);
    }
  }

  /** Whether drawn content of layer `index` is at a point of the layer's canvas. */
  layerHits(index, x, y) {
    return this.exports.fabrum_layer_hits(index, x, y) !== 0;
  }

  /** Draws every layer whole in the next frame: a layer got new canvases, or the theme changed. */
  redraw() {
    this.enter((e) => e.fabrum_invalidate());
  }

  /** The theme of the controls changed (the system's color scheme). */
  themeChanged() {
    this.redraw();
  }

  /** Frames that the module ran. */
  get frameCount() {
    return this.exports.fabrum_frame_count();
  }

  // ---- the frame loop ----

  /**
   * Makes sure that a frame runs when one is due, and that nothing is
   * scheduled when none is: a requestAnimationFrame when a frame is due now,
   * a timer for a frame in the future, and nothing when the app is idle.
   */
  schedule() {
    if (!this.exports) return;
    this.wake = false;
    const due = this.exports.fabrum_next_frame();
    if (due < 0) {
      this.cancelTimer();
      return;
    }
    const now = this.env.now();
    if (due <= now) {
      this.cancelTimer();
      if (this.rafId === null) this.rafId = this.env.requestAnimationFrame(() => this.tick());
    } else {
      // the frame is in the future: wait for it with a timer, not frames
      this.cancelTimer();
      this.timerId = this.env.setTimeout(() => {
        this.timerId = null;
        this.schedule();
      }, due - now);
    }
  }

  cancelTimer() {
    if (this.timerId !== null) {
      this.env.clearTimeout(this.timerId);
      this.timerId = null;
    }
  }

  /** A requestAnimationFrame callback. It checks again that a frame is due. */
  tick() {
    this.rafId = null;
    const due = this.exports.fabrum_next_frame();
    if (due >= 0 && due <= this.env.now()) {
      this.framesRun += 1;
      this.enter((e) => e.fabrum_frame(this.env.now()));
      // the hidden text input follows the focused editor of the frame
      this.input?.sync();
    } else {
      this.schedule();
    }
  }

  /** Runs the frame that is due now, without waiting for requestAnimationFrame. */
  flush() {
    if (!this.exports) return;
    if (this.rafId !== null) {
      this.env.cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
    this.tick();
  }

  /** Stops the host: cancels what is scheduled, and takes the controls' listeners off the page. */
  dispose() {
    this.stop();
    this.input?.dispose();
    this.viewport?.dispose();
    this.controls?.dispose();
    this.env.services?.dispose();
    this.a11y?.dispose();
    this.tasks.dispose();
  }

  /** Cancels what is scheduled. */
  stop() {
    this.cancelTimer();
    if (this.rafId !== null) {
      this.env.cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
  }
}

function roundedRect(ctx, x, y, w, h, tl, tr, br, bl) {
  ctx.beginPath();
  ctx.moveTo(x + tl, y);
  ctx.lineTo(x + w - tr, y);
  if (tr) ctx.arcTo(x + w, y, x + w, y + tr, tr);
  ctx.lineTo(x + w, y + h - br);
  if (br) ctx.arcTo(x + w, y + h, x + w - br, y + h, br);
  ctx.lineTo(x + bl, y + h);
  if (bl) ctx.arcTo(x, y + h, x, y + h - bl, bl);
  ctx.lineTo(x, y + tl);
  if (tl) ctx.arcTo(x, y, x + tl, y, tl);
  ctx.closePath();
}

// ---- the DOM binding ----

function modifiersOf(event) {
  return (
    (event.shiftKey ? MODIFIERS.shift : 0) |
    (event.ctrlKey ? MODIFIERS.control : 0) |
    (event.altKey ? MODIFIERS.alt : 0) |
    (event.metaKey ? MODIFIERS.super : 0) |
    (event.getModifierState?.("CapsLock") ? MODIFIERS.capsLock : 0)
  );
}

function deviceFlags() {
  const query = (q) => window.matchMedia?.(q).matches ?? false;
  const platform = navigator.userAgentData?.platform ?? navigator.platform ?? "";
  return (
    (query("(pointer: coarse)") ? FLAGS.coarsePointer : 0) |
    (query("(prefers-reduced-motion: reduce)") ? FLAGS.reducedMotion : 0) |
    (query("(prefers-color-scheme: dark)") ? FLAGS.dark : 0) |
    (/Mac|iPhone|iPad|iPod/.test(platform) ? FLAGS.apple : 0)
  );
}

/**
 * Starts an app in a page.
 *
 * `source` is the URL of the wasm module (relative to the page), a
 * Response, or bytes. `options.element` is the host element: the canvas
 * layers and the DOM controls are its children, and it takes input. It gets
 * `position: relative` unless it is positioned. Without one, a full-window
 * element is made. `options.controls: false` draws `app.widgets` instead of
 * making DOM controls. `options.base` is the URL that the app's relative page URLs
 * resolve against (see `app.platform.web.services`); it defaults to the directory
 * of the page.
 * Returns the `Fabrum` host.
 */
export async function start(source, options = {}) {
  const host = options.element ?? makeHostElement();
  const doc = host.ownerDocument;
  if (getComputedStyle(host).position === "static") host.style.position = "relative";
  host.style.overflow = "hidden";
  // fabrum takes pointer gestures: the browser does not pan or zoom the host
  host.style.touchAction = "none";
  host.style.userSelect = "none";
  host.style.webkitUserSelect = "none";
  host.style.webkitTouchCallout = "none";
  host.style.outline = "none";
  if (!host.hasAttribute("tabindex")) host.tabIndex = 0;

  const measureCanvas = doc.createElement("canvas");
  const env = {
    // `tasks` and `imports`: the app's own JS (see tasks.js)
    tasks: options.tasks,
    streams: options.streams,
    imports: options.imports,
    now: () => performance.now(),
    random: (bytes) => crypto.getRandomValues(bytes),
    log: (level, text) => console[LOG_METHODS[level] ?? "log"](text),
    createMeasureContext: () => measureCanvas.getContext("2d"),
    createLayer: (index) => {
      const canvas = doc.createElement("canvas");
      canvas.dataset.fabrumLayer = String(index);
      canvas.style.cssText = `position:absolute;left:0;top:0;width:100%;height:100%;display:block;pointer-events:none;z-index:${index}`;
      // layers are the first children, in order; DOM controls (added later) come after
      const before = [...host.children].find((c) => c.dataset?.fabrumLayer !== undefined && Number(c.dataset.fabrumLayer) > index);
      host.insertBefore(canvas, before ?? null);
      const ctx = canvas.getContext("2d");
      let size = [1, 1, 1];
      // A layer in a container is as large as the content, which can be longer than a
      // canvas can be. It is a `div` of the content's size with tiles in it: canvases
      // of at most TILE points, made only near the visible part (and a screen around it).
      const wrapper = doc.createElement("div");
      wrapper.dataset.fabrumLayer = String(index);
      wrapper.style.cssText = "position:absolute;left:0;top:0;pointer-events:none";
      const tiles = new Map();
      let tiled = false;
      const dropTiles = () => {
        for (const tile of tiles.values()) tile.canvas.remove();
        tiles.clear();
      };
      const layer = {
        get canvas() {
          return tiled ? wrapper : canvas;
        },
        ctx,
        /** The size of the view in CSS pixels when it is not the host (a container's content). */
        extent: null,
        scroller: null,
        resize(width, height, dpr) {
          size = [width, height, dpr];
          if (tiled) {
            dropTiles();
            layer.refresh();
          } else {
            applySingle();
          }
        },
        /**
         * Puts the layer in a view of this size and returns whether it was cleared (so the
         * module must draw it whole). A container's view (`extent`) scrolls in `scroller`;
         * the host's is null.
         */
        place(extent, scroller) {
          if (!extent) {
            if (!tiled && layer.extent === null) return false;
            tiled = false;
            layer.extent = null;
            dropTiles();
            wrapper.remove();
            applySingle();
            return true;
          }
          let changed = false;
          if (!tiled) {
            tiled = true;
            canvas.remove();
            changed = true;
          }
          if (!layer.extent || layer.extent[0] !== extent[0] || layer.extent[1] !== extent[1]) {
            layer.extent = extent;
            wrapper.style.width = `${extent[0]}px`;
            wrapper.style.height = `${extent[1]}px`;
            dropTiles();
            changed = true;
          }
          layer.scroller = scroller ?? null;
          return layer.refresh() || changed;
        },
        /** Makes the tiles near the visible part, and drops the far ones. Returns whether it made any. */
        refresh() {
          if (!tiled) return false;
          const [width, height, dpr] = size;
          const [w, h] = layer.extent;
          const sx = layer.scroller?.scrollLeft ?? 0;
          const sy = layer.scroller?.scrollTop ?? 0;
          const vw = layer.scroller?.clientWidth || width;
          const vh = layer.scroller?.clientHeight || height;
          const range = (from, to, limit) => [Math.max(0, Math.floor((from - to) / TILE)), Math.min(Math.ceil(limit / TILE) - 1, Math.floor((from + to * 2) / TILE))];
          const [x0, x1] = range(sx, vw, w);
          const [y0, y1] = range(sy, vh, h);
          let made = false;
          for (let ty = y0; ty <= y1; ty++) {
            for (let tx = x0; tx <= x1; tx++) {
              const key = `${tx},${ty}`;
              if (tiles.has(key)) continue;
              const tile = doc.createElement("canvas");
              const tw = Math.min(TILE, w - tx * TILE);
              const th = Math.min(TILE, h - ty * TILE);
              tile.style.cssText = `position:absolute;display:block;left:${tx * TILE}px;top:${ty * TILE}px;width:${tw}px;height:${th}px`;
              tile.width = Math.max(1, Math.round(tw * dpr));
              tile.height = Math.max(1, Math.round(th * dpr));
              wrapper.appendChild(tile);
              tiles.set(key, { canvas: tile, target: { ctx: tile.getContext("2d"), x: tx * TILE, y: ty * TILE, w: tw, h: th }, tx, ty });
              made = true;
            }
          }
          // tiles more than a screen beyond the near ones are dropped
          for (const [key, tile] of tiles) {
            if (tile.tx < x0 - 1 || tile.tx > x1 + 1 || tile.ty < y0 - 1 || tile.ty > y1 + 1) {
              tile.canvas.remove();
              tiles.delete(key);
            }
          }
          return made;
        },
        targets: () => (tiled ? [...tiles.values()].map((t) => t.target) : null),
      };
      const applySingle = () => {
        const [width, height, dpr] = size;
        canvas.style.width = "100%";
        canvas.style.height = "100%";
        canvas.width = Math.min(16384, Math.max(1, Math.round(width * dpr)));
        canvas.height = Math.min(16384, Math.max(1, Math.round(height * dpr)));
      };
      return layer;
    },
    requestAnimationFrame: (cb) => requestAnimationFrame(cb),
    cancelAnimationFrame: (id) => cancelAnimationFrame(id),
    setTimeout: (cb, ms) => setTimeout(cb, ms),
    clearTimeout: (id) => clearTimeout(id),
    setCursor: (name) => {
      host.style.cursor = name;
    },
    setBackground: (css) => {
      host.style.backgroundColor = css;
    },
  };

  // the services of the page: dialogs, menus, clipboard, file chooser, the page URL
  const services = new Services({ host, window, base: options.base });
  env.services = services;
  const fabrum = new Fabrum(env);
  // the host has focus without the focus event of the keyboard (Tab) moving drawn focus
  let focusingHost = false;
  const focusHost = () => {
    focusingHost = true;
    try {
      host.focus({ preventScroll: true });
    } finally {
      focusingHost = false;
    }
  };
  if (options.controls !== false) {
    fabrum.controls = new Controls({ doc, host, fabrum, focusHost, setBackground: env.setBackground, now: env.now, win: doc.defaultView });
  }
  if (options.accessibility !== false) {
    fabrum.a11y = new A11yMirror({ doc, host, fabrum, controls: fabrum.controls, isDomOwned: options.isDomOwned });
  }
  await fabrum.load(source);
  const size = () => {
    const rect = host.getBoundingClientRect();
    return [rect.width, rect.height, window.devicePixelRatio || 1];
  };
  const [width, height, dpr] = size();
  // drawn text editors are edited in place with a hidden text input (input.js): on by default
  // in every browser, so that drawn editors have an input method; `inlineText: false` turns it off
  const inline = (options.inlineText ?? true) && InlineText.supported(fabrum);
  if (!fabrum.start(width, height, dpr, deviceFlags() | (inline ? FLAGS.inlineText : 0))) throw new Error("fabrum: the app failed to start; see the console");
  // for tests and scripts that drive the page
  host.fabrum = fabrum;
  services.attach(fabrum);
  if (inline) fabrum.input = new InlineText({ fabrum, host, focusHost });
  attachInput(fabrum, host, size, () => focusingHost);
  watchSize(fabrum, host, size);
  // the safe area, and the part of the page that the on-screen keyboard leaves
  if (options.viewport !== false) fabrum.viewport = watchViewport({ fabrum, host });
  return fabrum;
}

function makeHostElement() {
  const host = document.createElement("div");
  host.style.cssText = "position:fixed;inset:0";
  document.body.append(host);
  return host;
}

/** Redraws at the new size when the host or the device pixel ratio changes. */
function watchSize(fabrum, host, size) {
  const apply = () => fabrum.resize(...size());
  if (typeof ResizeObserver !== "undefined") new ResizeObserver(apply).observe(host);
  else window.addEventListener("resize", apply);
  // a change of devicePixelRatio (zoom, another screen) fires no resize event on the host
  const watchRatio = () => {
    const query = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`);
    query.addEventListener(
      "change",
      () => {
        apply();
        watchRatio();
      },
      { once: true },
    );
  };
  if (window.matchMedia) watchRatio();
}

const LINE_PIXELS = 16;
/** The longest side of a tile of a container's canvas layer, in CSS pixels. */
const TILE = 2048;

function attachInput(fabrum, host, size, isFocusingHost) {
  const controls = fabrum.controls;
  const point = (event) => {
    const rect = host.getBoundingClientRect();
    return [event.clientX - rect.left, event.clientY - rect.top];
  };

  // ---- pointer: mouse, pen and touch, one primary pointer ----
  let longPress = null;
  const clearLongPress = () => {
    if (longPress) clearTimeout(longPress.timer);
    longPress = null;
  };
  const send = (event, long = false) => {
    const [x, y] = point(event);
    return fabrum.pointer(x, y, event.buttons, modifiersOf(event), long);
  };

  // Where a pointer event goes. A DOM control takes the pointer, unless drawn
  // content (a canvas layer above it, with something drawn at the point)
  // covers it: then the module gets the whole gesture. The empty space of the
  // host and of a scroll view is the module's.
  let gesture = false;
  let hoverCleared = false;
  const routedToControl = (event) => {
    if (!controls || gesture || event.target === host) return false;
    if (!controls.owner(event.target)) return false;
    return !controls.drawnAbove(event.target, event.clientX, event.clientY);
  };

  host.addEventListener(
    "pointerdown",
    (event) => {
      if (!event.isPrimary) return;
      if (routedToControl(event)) return;
      const overControl = controls && event.target !== host && controls.owner(event.target);
      gesture = true;
      if (overControl) {
        // the control below must not see this press, nor take focus from the drawn content
        event.stopPropagation();
        event.preventDefault();
      }
      // the hidden text input of a drawn editor keeps the keyboard through a tap
      if (!fabrum.input?.focused()) host.focus({ preventScroll: true });
      try {
        host.setPointerCapture(event.pointerId);
      } catch {
        // the pointer is gone already
      }
      if (send(event)) event.preventDefault();
      if (event.pointerType === "touch") {
        const [x, y] = point(event);
        longPress = {
          x,
          y,
          timer: setTimeout(() => {
            if (longPress) send(event, true);
            longPress = null;
          }, 500),
        };
      }
    },
    true,
  );
  // the compatibility events of a press that the module took, and the click that follows it
  for (const type of ["mousedown", "click", "dblclick", "contextmenu"]) {
    host.addEventListener(
      type,
      (event) => {
        if (!gesture || !controls || event.target === host || !controls.owner(event.target)) return;
        event.stopPropagation();
        event.preventDefault();
      },
      true,
    );
  }
  host.addEventListener(
    "pointermove",
    (event) => {
      if (!event.isPrimary) return;
      if (routedToControl(event)) {
        // over a control: nothing drawn is hovered
        if (!hoverCleared) {
          hoverCleared = true;
          fabrum.pointer(-1e4, -1e4, 0, modifiersOf(event));
        }
        return;
      }
      hoverCleared = false;
      if (longPress) {
        const [x, y] = point(event);
        if (Math.hypot(x - longPress.x, y - longPress.y) > 10) clearLongPress();
      }
      send(event);
    },
    true,
  );
  const release = (event) => {
    if (!event.isPrimary) return;
    if (!gesture) return;
    clearLongPress();
    if (send(event)) event.preventDefault();
    // a tap on a drawn editor: its text input takes the keyboard in this gesture
    if (event.buttons === 0) fabrum.input?.tap();
    if (event.buttons === 0) {
      // the click that follows is still the module's; the next press decides again
      setTimeout(() => (gesture = false), 0);
    }
  };
  host.addEventListener("pointerup", release, true);
  host.addEventListener("pointercancel", (event) => {
    if (!event.isPrimary) return;
    clearLongPress();
    gesture = false;
    fabrum.pointerCancel();
  });
  host.addEventListener("lostpointercapture", (event) => {
    // the capture ended without a release (a cancel, or the element left the page)
    if (event.isPrimary && event.buttons !== 0) fabrum.pointerCancel();
  });
  host.addEventListener("pointerleave", (event) => {
    // not over the app: nothing is hovered. A press keeps the pointer by capture.
    if (event.isPrimary && event.buttons === 0) fabrum.pointer(-1e4, -1e4, 0, modifiersOf(event));
  });

  // ---- wheel ----
  host.addEventListener(
    "wheel",
    (event) => {
      // ctrl + wheel is the browser's zoom
      if (event.ctrlKey) return;
      // a control that scrolls (a text area, a list) keeps its wheel
      if (routedToControl(event)) return;
      const unit = event.deltaMode === 1 ? LINE_PIXELS : event.deltaMode === 2 ? size()[1] : 1;
      const [x, y] = point(event);
      if (fabrum.wheel(x, y, event.deltaX * unit, event.deltaY * unit, event.buttons, modifiersOf(event))) event.preventDefault();
    },
    { passive: false },
  );

  // ---- keyboard ----
  // Shift-Tab into the host starts on another element, so the direction is read in the capture phase
  let lastShift = false;
  host.ownerDocument.addEventListener("keydown", (event) => (lastShift = event.shiftKey), true);
  host.addEventListener("keydown", (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    const control = controls && event.target !== host ? controls.owner(event.target) : null;
    if (control) {
      controlKey(event, control);
      return;
    }
    // Tab at the end of the Tab order leaves the app, to the page around it
    if (event.key === "Tab" && !event.ctrlKey && !event.altKey && !event.metaKey) {
      const forward = !event.shiftKey;
      if (fabrum.focusWraps(forward)) {
        fabrum.blurFocus();
        // with no element to go to, the browser's own Tab goes on from here
        if (exitFocus(host, forward)) event.preventDefault();
        return;
      }
    }
    if (fabrum.key(event.repeat ? 1 : 0, modifiersOf(event), event.key, event.code)) event.preventDefault();
  });
  // The keyboard goes on to the page. Shift-Tab would meet the host first (it is a tab stop),
  // so the host is not one for this key.
  const leaveHost = (forward) => {
    if (forward) return;
    host.tabIndex = -1;
    setTimeout(() => (host.tabIndex = 0), 0);
  };
  host.addEventListener("keyup", (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    // a DOM control has its own keys
    if (controls && event.target !== host && controls.owner(event.target)) return;
    if (fabrum.key(2, modifiersOf(event), event.key, event.code)) event.preventDefault();
  });

  // A key in a DOM control: Tab moves along the module's chain, which has the
  // controls and the drawn elements together. Return reaches a default button
  // unless the control uses it. The control keeps every other key.
  const controlKey = (event, control) => {
    // text: its links handle their own keys, and Tab goes on in the page
    if (control.kind === "rich_text") return;
    const plain = !event.ctrlKey && !event.altKey && !event.metaKey;
    if (event.key === "Tab" && plain) {
      const forward = !event.shiftKey;
      if (fabrum.focusWraps(forward)) {
        // the end of the chain: the keyboard goes on to the page
        leaveHost(forward);
        return;
      }
      event.preventDefault();
      fabrum.focusMove(forward);
    } else if (event.key === "Enter" && plain && !event.shiftKey && !["button", "text_field", "text_area", "search_field", "secure_field", "stepper", "dropdown"].includes(control.kind)) {
      if (fabrum.key(0, 0, event.key, event.code)) event.preventDefault();
      fabrum.key(2, 0, event.key, event.code);
    }
  };

  // ---- focus ----
  host.addEventListener("focus", () => {
    // reached by the keyboard (Tab): focus the first drawn element, or the last for Shift-Tab.
    // Not when the module gave the host focus itself.
    if (!isFocusingHost() && !fabrum.env.services?.restoringFocus && host.matches(":focus-visible")) fabrum.focusMove(!lastShift);
  });
  host.addEventListener("blur", (event) => {
    // focus that moves to an element inside the host (a mirror element that follows
    // drawn focus, a control) does not end a press
    if (event.relatedTarget && host.contains(event.relatedTarget)) return;
    clearLongPress();
    fabrum.pointerCancel();
  });
}
