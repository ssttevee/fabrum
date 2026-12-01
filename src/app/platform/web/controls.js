// controls.js: DOM controls for fabrum's web platform.
//
// `Controls` is the page side of `app.native.Backend`: the module calls it
// (through the `native_*` imports of fabrum.js) to make, change, place and
// destroy DOM elements for `app.widgets`, and it calls the module back (through
// `hooks.emit`) with what the user did. The record formats that the module
// writes are in src/app/platform/web/wire.zig, and `Reader` reads them.
//
// It uses a small part of the DOM through the `doc` it is given, so a test can
// run it on a fake DOM in Node.
//
// Sections: wire format · CSS · element kinds · Controls (records, values,
// frames, measure, focus, stacking) · pointer routing · theme.

import { readRichText, richTextBuilder, installCopy } from "./text.js";

// ---- wire format ----

/** The kinds of `native.Spec`, in the order of the union. */
export const KINDS = [
  "button", "checkbox", "switch", "slider", "text_field", "text_area", "search_field", "secure_field",
  "progress", "spinner", "dropdown", "radio_group", "stepper", "label", "menu_item", "alert", "scroll_view", "rich_text", "extension",
];

/** The kinds of events of `fabrum_native_event`. */
export const EVENTS = { activate: 0, toggle: 1, number: 2, text: 3, select: 4, submit: 5, focus: 6, compositionEnd: 7, scroll: 8, link: 9, response: 10 };

/** Reads the records of wire.zig from a `DataView`. */
export class Reader {
  constructor(view, decoder) {
    this.view = view;
    this.decoder = decoder;
    this.at = 0;
  }

  u32() {
    const v = this.view.getUint32(this.at, true);
    this.at += 4;
    return v;
  }

  f32() {
    const v = this.view.getFloat32(this.at, true);
    this.at += 4;
    return v;
  }

  f64() {
    const v = this.view.getFloat64(this.at, true);
    this.at += 8;
    return v;
  }

  flag() {
    return this.u32() !== 0;
  }

  str() {
    const len = this.u32();
    const s = this.decoder.decode(new Uint8Array(this.view.buffer, this.view.byteOffset + this.at, len));
    this.at += (len + 3) & ~3;
    return s;
  }

  strings() {
    const n = this.u32();
    const list = [];
    for (let i = 0; i < n; i++) list.push(this.str());
    return list;
  }

  optional() {
    const has = this.flag();
    const v = this.f64();
    return has ? v : null;
  }

  /** A spec record as an object with `kind` and the fields of `native.Spec`. */
  spec() {
    const kind = KINDS[this.u32()] ?? "extension";
    switch (kind) {
      case "button":
        return { kind, title: this.str(), enabled: this.flag(), isDefault: this.u32() === 1 };
      case "checkbox":
      case "switch":
        return { kind, title: this.str(), enabled: this.flag() };
      case "slider":
        return { kind, min: this.f64(), max: this.f64(), enabled: this.flag() };
      case "text_field":
      case "text_area":
      case "search_field":
      case "secure_field":
        return { kind, placeholder: this.str(), enabled: this.flag() };
      case "progress":
        return { kind, value: this.optional() };
      case "spinner":
        return { kind, small: this.u32() === 0 };
      case "dropdown":
      case "radio_group":
        return { kind, enabled: this.flag(), horizontal: this.flag(), items: this.strings() };
      case "stepper":
        return { kind, min: this.f64(), max: this.f64(), step: this.f64(), enabled: this.flag() };
      case "label":
        return { kind, text: this.str(), wrap: this.flag(), selectable: this.flag(), fontSize: this.optional(), secondary: this.flag() };
      case "scroll_view":
        return { kind, horizontal: this.flag(), vertical: this.flag() };
      case "alert":
        return { kind, title: this.str(), message: this.str(), buttons: this.strings() };
      case "rich_text":
        return readRichText(this);
      default:
        return { kind };
    }
  }

  /** A value record: `{ none }`, `{ toggle }`, `{ number }`, `{ text }` or `{ selection }` (null for none). */
  value() {
    switch (this.u32()) {
      case 1:
        return { toggle: this.flag() };
      case 2:
        return { number: this.f64() };
      case 3:
        return { text: this.str() };
      case 4: {
        const has = this.flag();
        const index = this.u32();
        return { selection: has ? index : null };
      }
      default:
        return {};
    }
  }

  /** A scene record: `{ scopes: [{ handle, slots: [[kind, value]] }], offsets: [[x, y]] }`. */
  scene() {
    const scopes = [];
    for (let n = this.u32(); n > 0; n--) {
      const handle = this.u32();
      const slots = [];
      for (let i = this.u32(); i > 0; i--) slots.push([this.u32(), this.u32()]);
      scopes.push({ handle, slots });
    }
    const offsets = [];
    for (let n = this.u32(); n > 0; n--) offsets.push([this.f32(), this.f32()]);
    return { scopes, offsets };
  }
}

// ---- CSS ----

const STYLE = `
[data-fabrum-host]{color-scheme:light dark}
.fabrum-control{position:absolute;left:0;top:0;margin:0;box-sizing:border-box;font:14px system-ui,sans-serif;color:CanvasText;-webkit-user-select:none;user-select:none}
.fabrum-control input,.fabrum-control textarea,.fabrum-control select,.fabrum-control button{font:inherit;color:inherit;margin:0;box-sizing:border-box}
input.fabrum-control,textarea.fabrum-control{-webkit-user-select:text;user-select:text}
textarea.fabrum-control{resize:none}
.fabrum-check{display:flex;align-items:center;gap:6px;white-space:nowrap}
.fabrum-check input{flex:none}
.fabrum-switch input{appearance:none;-webkit-appearance:none;width:36px;height:20px;border-radius:10px;background:color-mix(in srgb,CanvasText 28%,transparent);position:relative;transition:background .15s}
.fabrum-switch input::before{content:"";position:absolute;left:2px;top:2px;width:16px;height:16px;border-radius:50%;background:Canvas;box-shadow:0 1px 2px rgb(0 0 0/.3);transition:transform .15s}
.fabrum-switch input:checked{background:Highlight;background:AccentColor}
.fabrum-switch input:checked::before{transform:translateX(16px)}
.fabrum-switch input:disabled{opacity:.5}
.fabrum-switch input:focus-visible{outline:2px solid Highlight;outline:2px solid AccentColor;outline-offset:2px}
.fabrum-radios{border:0;padding:0;min-width:0;display:flex;flex-direction:column;gap:4px}
.fabrum-radios.horizontal{flex-direction:row;gap:12px}
.fabrum-radios label{display:flex;align-items:center;gap:6px;white-space:nowrap}
.fabrum-label{white-space:pre-wrap;overflow-wrap:anywhere;pointer-events:none}
.fabrum-label.nowrap{white-space:pre;overflow:hidden;text-overflow:ellipsis}
.fabrum-label.selectable{pointer-events:auto;-webkit-user-select:text;user-select:text}
.fabrum-label.secondary{color:color-mix(in srgb,CanvasText 60%,transparent)}
.fabrum-rich{pointer-events:none}
.fabrum-rich.selectable{pointer-events:auto;-webkit-user-select:text;user-select:text;cursor:text}
.fabrum-rich a{pointer-events:auto;cursor:pointer}
.fabrum-rich a:focus-visible{outline:2px solid Highlight;outline:2px solid AccentColor;outline-offset:1px}
.fabrum-progress{pointer-events:none}
.fabrum-spinner{pointer-events:none;width:20px;height:20px;border-radius:50%;border:2px solid color-mix(in srgb,CanvasText 20%,transparent);border-top-color:Highlight;border-top-color:AccentColor;animation:fabrum-spin .8s linear infinite}
.fabrum-spinner.small{width:14px;height:14px}
@media (prefers-reduced-motion:reduce){.fabrum-spinner{animation-duration:2.4s}}
@keyframes fabrum-spin{to{transform:rotate(360deg)}}
.fabrum-scroll{touch-action:pan-x pan-y}
.fabrum-content{position:relative}
.fabrum-probes{position:absolute;left:0;top:0;width:100000px;height:0;overflow:hidden;visibility:hidden;pointer-events:none}
`;

// ---- element kinds ----
//
// A kind builds one control: `{ el, input, ... }`. `el` is the element that
// has the frame. `input` is the element that has the focus, or null.
// `apply(spec)` sets the props, `set(value)` writes a value (only when it
// differs from what the element shows), and `focusable` says whether the
// element joins the focus chain.

const text = (value) => (typeof value === "number" ? String(value) : value);

function make(doc, tag, className) {
  const el = doc.createElement(tag);
  el.className = `fabrum-control ${className}`.trim();
  return el;
}

function checkLike(ctl, rec, className, role) {
  const el = make(ctl.doc, "label", className);
  const input = ctl.doc.createElement("input");
  input.type = "checkbox";
  if (role) input.setAttribute("role", role);
  const title = ctl.doc.createElement("span");
  el.append(input, title);
  input.addEventListener("change", () => ctl.emit(rec, EVENTS.toggle, input.checked ? 1 : 0));
  return {
    el,
    input,
    focusable: true,
    apply(spec) {
      input.disabled = !spec.enabled;
      title.textContent = spec.title;
      title.style.display = spec.title === "" ? "none" : "";
      // a switch has no visible label: the title still names it for assistive technology
      if (role && spec.title !== "") input.setAttribute("aria-label", spec.title);
    },
    set(value) {
      if (value.toggle !== undefined && input.checked !== value.toggle) input.checked = value.toggle;
    },
  };
}

function textLike(ctl, rec, tag, type) {
  const input = make(ctl.doc, tag, "");
  if (type) input.type = type;
  input.setAttribute("autocomplete", "off");
  input.setAttribute("spellcheck", "false");
  const multiline = tag === "textarea";
  input.addEventListener("compositionstart", () => {
    rec.composing = true;
  });
  input.addEventListener("compositionend", () => {
    rec.composing = false;
    ctl.compositionEnded = ctl.now();
    // the committed text, once; then the end of the composition, which
    // lets the runtime write a value that it held back
    ctl.reportText(rec, input);
    ctl.emit(rec, EVENTS.compositionEnd);
  });
  input.addEventListener("input", (event) => {
    // marked text is not reported: the commit that ends the composition is
    if (rec.composing || event.isComposing) return;
    ctl.reportText(rec, input);
  });
  if (!multiline) {
    input.addEventListener("keydown", (event) => {
      if (event.key !== "Enter" || event.isComposing || event.keyCode === 229 || rec.composing) return;
      // Safari sends the Return that commits a composition after compositionend
      if (ctl.now() - ctl.compositionEnded < 50) return;
      ctl.emit(rec, EVENTS.submit);
    });
  }
  return {
    el: input,
    input,
    focusable: true,
    apply(spec) {
      input.disabled = !spec.enabled;
      if (spec.placeholder) input.setAttribute("placeholder", spec.placeholder);
      else input.removeAttribute("placeholder");
    },
    set(value) {
      if (value.text === undefined || rec.composing) return;
      rec.reported = value.text;
      if (input.value !== value.text) input.value = value.text;
    },
  };
}

function numberLike(ctl, rec, type) {
  const input = make(ctl.doc, "input", type === "range" ? "fabrum-slider" : "fabrum-stepper");
  input.type = type;
  input.addEventListener("input", () => {
    const n = type === "number" ? input.valueAsNumber : Number(input.value);
    if (Number.isFinite(n)) {
      rec.reported = n;
      ctl.emit(rec, EVENTS.number, n);
    }
  });
  return {
    el: input,
    input,
    focusable: true,
    apply(spec) {
      input.disabled = !spec.enabled;
      // the range of a slider is set before its value, which the browser clamps
      input.setAttribute("min", String(spec.min));
      input.setAttribute("max", String(spec.max));
      input.setAttribute("step", type === "range" ? "any" : String(spec.step));
    },
    set(value) {
      if (value.number === undefined) return;
      const shown = type === "number" ? input.valueAsNumber : Number(input.value);
      if (shown !== value.number) input.value = String(value.number);
      rec.reported = value.number;
    },
  };
}

const BUILDERS = {
  button(ctl, rec) {
    const el = make(ctl.doc, "button", "");
    el.type = "button";
    el.addEventListener("click", () => ctl.emit(rec, EVENTS.activate));
    return {
      el,
      input: el,
      focusable: true,
      apply(spec) {
        el.disabled = !spec.enabled;
        el.textContent = spec.title;
        if (spec.isDefault) el.setAttribute("data-default", "");
        else el.removeAttribute("data-default");
      },
      set() {},
    };
  },
  checkbox: (ctl, rec) => checkLike(ctl, rec, "fabrum-check", null),
  switch: (ctl, rec) => checkLike(ctl, rec, "fabrum-check fabrum-switch", "switch"),
  slider: (ctl, rec) => numberLike(ctl, rec, "range"),
  stepper: (ctl, rec) => numberLike(ctl, rec, "number"),
  text_field: (ctl, rec) => textLike(ctl, rec, "input", "text"),
  text_area: (ctl, rec) => textLike(ctl, rec, "textarea", null),
  search_field: (ctl, rec) => textLike(ctl, rec, "input", "search"),
  secure_field: (ctl, rec) => textLike(ctl, rec, "input", "password"),
  progress(ctl) {
    const el = make(ctl.doc, "progress", "fabrum-progress");
    el.setAttribute("max", "1");
    return {
      el,
      input: null,
      focusable: false,
      apply(spec) {
        if (spec.value === null) el.removeAttribute("value");
        else el.setAttribute("value", String(Math.min(1, Math.max(0, spec.value))));
      },
      set() {},
    };
  },
  spinner(ctl) {
    const el = make(ctl.doc, "div", "fabrum-spinner");
    el.setAttribute("role", "progressbar");
    el.setAttribute("aria-busy", "true");
    el.setAttribute("aria-label", "Loading");
    return {
      el,
      input: null,
      focusable: false,
      apply(spec) {
        el.className = `fabrum-control fabrum-spinner${spec.small ? " small" : ""}`;
      },
      set() {},
    };
  },
  dropdown(ctl, rec) {
    const el = make(ctl.doc, "select", "");
    el.addEventListener("change", () => {
      rec.reported = el.selectedIndex;
      if (el.selectedIndex >= 0) ctl.emit(rec, EVENTS.select, el.selectedIndex);
    });
    let items = null;
    return {
      el,
      input: el,
      focusable: true,
      apply(spec) {
        el.disabled = !spec.enabled;
        if (items === null || items.length !== spec.items.length || items.some((s, i) => s !== spec.items[i])) {
          const keep = el.selectedIndex;
          el.textContent = "";
          for (const label of spec.items) {
            const option = ctl.doc.createElement("option");
            option.textContent = label;
            el.append(option);
          }
          items = spec.items;
          if (keep >= 0 && keep < items.length) el.selectedIndex = keep;
          else el.selectedIndex = -1;
        }
      },
      set(value) {
        if (value.selection === undefined) return;
        const index = value.selection === null ? -1 : value.selection;
        if (el.selectedIndex !== index) el.selectedIndex = index;
        rec.reported = index;
      },
    };
  },
  radio_group(ctl, rec) {
    const el = make(ctl.doc, "fieldset", "fabrum-radios");
    let radios = [];
    let items = null;
    let selected = null;
    let enabled = true;
    const mark = () => radios.forEach((radio, i) => (radio.checked = i === selected));
    return {
      el,
      get input() {
        // the checked radio, or the first: what focus() gives the group
        return radios.find((r) => r.checked) ?? radios[0] ?? null;
      },
      focusable: true,
      apply(spec) {
        enabled = spec.enabled;
        el.disabled = !spec.enabled;
        el.className = `fabrum-control fabrum-radios${spec.horizontal ? " horizontal" : ""}`;
        if (items === null || items.length !== spec.items.length || items.some((s, i) => s !== spec.items[i])) {
          el.textContent = "";
          radios = spec.items.map((label, i) => {
            const row = ctl.doc.createElement("label");
            const radio = ctl.doc.createElement("input");
            radio.type = "radio";
            radio.name = `fabrum-radio-${rec.handle}`;
            radio.addEventListener("change", () => {
              if (!radio.checked) return;
              selected = i;
              rec.reported = i;
              ctl.emit(rec, EVENTS.select, i);
            });
            const span = ctl.doc.createElement("span");
            span.textContent = label;
            row.append(radio, span);
            el.append(row);
            return radio;
          });
          items = spec.items;
          mark();
        }
      },
      set(value) {
        if (value.selection === undefined) return;
        selected = value.selection;
        rec.reported = selected;
        mark();
      },
      get enabled() {
        return enabled;
      },
    };
  },
  label(ctl) {
    const el = make(ctl.doc, "div", "fabrum-label");
    return {
      el,
      input: null,
      focusable: false,
      apply(spec) {
        el.className = `fabrum-control fabrum-label${spec.wrap ? "" : " nowrap"}${spec.selectable ? " selectable" : ""}${spec.secondary ? " secondary" : ""}`;
        el.textContent = spec.text;
        el.style.fontSize = spec.fontSize === null ? "" : `${spec.fontSize}px`;
      },
      set() {},
    };
  },
  rich_text: (ctl, rec) => richTextBuilder(ctl, rec, EVENTS),
  scroll_view(ctl, rec) {
    const el = make(ctl.doc, "div", "fabrum-scroll");
    // some browsers make a scroller a tab stop: only controls are stops
    el.setAttribute("tabindex", "-1");
    const content = ctl.doc.createElement("div");
    content.className = "fabrum-content";
    el.append(content);
    el.addEventListener("scroll", () => {
      // canvas tiles come first, so that the frame that the offset asks for draws them
      ctl.scrolled(rec);
      ctl.emit(rec, EVENTS.scroll, el.scrollLeft, el.scrollTop);
    });
    return {
      el,
      content,
      input: null,
      focusable: false,
      apply(spec) {
        el.style.overflowX = spec.horizontal ? "auto" : "hidden";
        el.style.overflowY = spec.vertical ? "auto" : "hidden";
      },
      set() {},
    };
  },
};

/** Kinds that take the pointer when drawn content is not over them. */
const NO_POINTER = new Set(["progress", "spinner"]);

// ---- Controls ----

/**
 * The DOM controls of one host element.
 *
 * `options`: `doc` (the document), `host` (the host element), `fabrum` (the
 * `Fabrum`, for its layers and events), `focusHost()`, `setBackground(css)`,
 * `now()` and `win` (for `getComputedStyle` and `matchMedia`).
 */
export class Controls {
  constructor({ doc, host, fabrum, focusHost, setBackground, now, win }) {
    this.doc = doc;
    this.host = host;
    this.fabrum = fabrum;
    this.focusHost = focusHost ?? (() => host.focus?.());
    this.setBackground = setBackground ?? (() => {});
    this.now = now ?? (() => Date.now());
    this.win = win ?? doc.defaultView;
    this.records = new Map();
    this.byElement = new Map();
    this.nextHandle = 1;
    /** While true, focus events from moving elements in the page are not reported. */
    this.quiet = false;
    this.compositionEnded = -1e9;
    this.themeGeneration = 0;
    this.themeCache = null;
    this.probes = new Map();
    /** Sizes of rich text paragraphs, by content, limit and theme (see text.js). */
    this.textSizes = new Map();
    this.layersPlaced = new Map();

    const style = doc.createElement("style");
    style.setAttribute("data-fabrum", "");
    style.textContent = STYLE;
    (doc.head ?? host).appendChild(style);
    this.style = style;
    host.setAttribute("data-fabrum-host", "");

    this.probeRoot = doc.createElement("div");
    this.probeRoot.className = "fabrum-probes";
    this.probeRoot.setAttribute("aria-hidden", "true");
    host.appendChild(this.probeRoot);

    this.watchTheme();
    this.removeCopy = installCopy(this);
  }

  // ---- records ----

  /** Makes the control of a spec. Returns its handle, or 0 if it has none. */
  create(idLo, idHi, spec, value, parent) {
    const rec = { handle: this.nextHandle++, idLo, idHi, kind: spec.kind, spec, parent, composing: false, reported: null, version: 0, focused: false, frame: null, content: null, measured: null };
    const builder = BUILDERS[spec.kind];
    if (builder) {
      rec.control = builder(this, rec);
      rec.el = rec.control.el;
      this.byElement.set(rec.el, rec);
      this.setupFocus(rec);
      rec.control.apply(spec);
      rec.control.set(value);
      if (NO_POINTER.has(spec.kind)) rec.el.style.pointerEvents = "none";
    }
    this.records.set(rec.handle, rec);
    // a declared alert is shown by the services, until it is answered or no longer declared
    if (spec.kind === "alert") this.fabrum.env?.services?.showAlert(this, rec, spec);
    return rec.handle;
  }

  update(handle, spec) {
    const rec = this.records.get(handle);
    if (!rec?.control) return;
    rec.spec = spec;
    rec.version += 1;
    rec.control.apply(spec);
  }

  destroy(handle) {
    const rec = this.records.get(handle);
    if (!rec) return;
    this.records.delete(handle);
    if (rec.kind === "alert") this.fabrum.env?.services?.dismissAlert(rec);
    if (!rec.el) return;
    this.byElement.delete(rec.el);
    // removing the focused element must not report a loss that the runtime caused
    const was = this.quiet;
    this.quiet = true;
    rec.el.remove();
    this.quiet = was;
  }

  setValue(handle, value) {
    this.records.get(handle)?.control?.set(value);
  }

  composing(handle) {
    return this.records.get(handle)?.composing === true;
  }

  /** Reports a text control's text, if it changed since the last report. */
  reportText(rec, input) {
    const now = input.value;
    if (rec.reported === now) return;
    rec.reported = now;
    this.emit(rec, EVENTS.text, 0, 0, now);
  }

  emit(rec, kind, a = 0, b = 0, string = null) {
    this.fabrum.nativeEvent(rec.idLo, rec.idHi, kind, a, b, string);
  }

  // ---- frames and measure ----

  setFrame(handle, x, y, w, h) {
    const rec = this.records.get(handle);
    if (!rec?.el) return;
    const s = rec.el.style;
    s.left = `${x}px`;
    s.top = `${y}px`;
    s.width = `${w}px`;
    s.height = `${h}px`;
    rec.frame = [x, y, w, h];
  }

  setContentSize(handle, w, h) {
    const rec = this.records.get(handle);
    if (!rec?.control?.content) return;
    rec.content = [w, h];
    rec.control.content.style.width = `${w}px`;
    rec.control.content.style.height = `${h}px`;
  }

  /** A scroll view scrolled: its canvas layers get the tiles for what is now near. */
  scrolled(rec) {
    let made = false;
    for (const layer of rec.layers ?? []) if (layer.refresh?.()) made = true;
    if (made) this.fabrum.redraw?.();
  }

  /** Scrolls a scroll view: the browser reports the new offset as a scroll event. */
  scrollTo(handle, x, y) {
    const el = this.records.get(handle)?.el;
    if (!el || this.records.get(handle).kind !== "scroll_view") return;
    el.scrollLeft = x;
    el.scrollTop = y;
  }

  /**
   * The natural size of a control: from a probe element of the same kind in
   * an offscreen container, with the same CSS. A negative limit is none.
   * Cached for the control's props, the limit and the theme.
   */
  measure(handle, maxWidth, maxHeight) {
    const rec = this.records.get(handle);
    if (!rec?.control) return [0, 0];
    if (rec.control.measure) return rec.control.measure(maxWidth, maxHeight);
    const key = `${rec.version}|${maxWidth}|${maxHeight}|${this.themeGeneration}`;
    if (rec.measured?.key === key) return rec.measured.size;
    const size = this.measureSpec(rec.spec, maxWidth, maxHeight);
    rec.measured = { key, size };
    return size;
  }

  measureSpec(spec, maxWidth, maxHeight) {
    let probe = this.probes.get(spec.kind);
    if (!probe) {
      const stub = { handle: 0, idLo: 0, idHi: 0, composing: false };
      probe = BUILDERS[spec.kind]?.({ doc: this.doc, emit() {}, reportText() {}, now: () => 0 }, stub);
      if (!probe) return [0, 0];
      this.probes.set(spec.kind, probe);
      this.probeRoot.appendChild(probe.el);
    }
    probe.apply(spec);
    const s = probe.el.style;
    s.maxWidth = maxWidth >= 0 ? `${maxWidth}px` : "";
    s.maxHeight = maxHeight >= 0 ? `${maxHeight}px` : "";
    const rect = probe.el.getBoundingClientRect();
    // whole sixty-fourths: a size that rounds down would clip or wrap text
    const up = (v) => Math.ceil(v * 64 - 1e-6) / 64;
    return [up(rect.width), up(rect.height)];
  }

  // ---- focus ----

  setupFocus(rec) {
    const { el, control } = rec;
    if (!control.focusable) return;
    el.addEventListener("focusin", () => {
      if (rec.focused) return;
      rec.focused = true;
      if (!this.quiet) this.emit(rec, EVENTS.focus, 1);
    });
    el.addEventListener("focusout", (event) => {
      // moving between the radios of a group stays in the control
      if (event.relatedTarget && el.contains(event.relatedTarget)) return;
      if (!rec.focused) return;
      rec.focused = false;
      if (!this.quiet) this.emit(rec, EVENTS.focus, 0);
    });
  }

  canFocus(handle) {
    const rec = this.records.get(handle);
    if (!rec?.control?.focusable) return false;
    const input = rec.control.input;
    return !!input && !input.disabled && !rec.el.disabled;
  }

  /** `kind` 0 gives focus to a control, 1 to the canvas (the host), 2 takes it from every control. */
  focus(kind, handle) {
    if (kind === 0) {
      const input = this.records.get(handle)?.control?.input;
      input?.focus({ preventScroll: true });
    } else if (kind === 1) {
      this.focusHost();
    } else {
      const active = this.doc.activeElement;
      if (active && this.owner(active)) active.blur();
    }
  }

  // ---- stacking ----

  /**
   * Puts the controls and the canvas layers of the scene in their parents, in
   * the order of the slots, with matching `z-index`. Only the nodes out of
   * place move, because moving a node takes its focus away. Returns whether
   * a canvas was resized or took a new view (so it is blank, and the module
   * must draw it whole). A layer's `place(extent, scroller)` puts its canvas
   * in a view: the size of a container's content and the element that
   * scrolls it, or null for the host.
   */
  present(scene) {
    const doc = this.doc;
    const active = doc.activeElement;
    const hadFocus = active && this.owner(active) ? active : null;
    this.quiet = true;
    let blank = false;
    const used = new Set();
    for (const scope of scene.scopes) {
      const parentRec = scope.handle === 0 ? null : this.records.get(scope.handle);
      const parent = parentRec ? parentRec.control?.content : this.host;
      if (!parent) continue;
      const extent = parentRec?.content ?? null;
      const nodes = [];
      if (parentRec) parentRec.layers = [];
      scope.slots.forEach(([kind, value], z) => {
        let node = null;
        if (kind === 0) {
          const layer = this.fabrum.layer(value);
          used.add(value);
          if (layer.place?.(extent, parentRec?.el)) blank = true;
          if (parentRec) parentRec.layers.push(layer);
          node = layer.canvas;
        } else {
          node = this.records.get(value)?.el ?? null;
        }
        if (!node) return;
        node.style.zIndex = String(z);
        nodes.push(node);
      });
      // the probe container, which is in the host, is not part of the order
      const skip = (n) => (n === this.probeRoot ? n.nextSibling : n);
      let cursor = skip(parent.firstChild);
      for (const node of nodes) {
        if (node === cursor) cursor = skip(cursor.nextSibling);
        else parent.insertBefore(node, cursor);
      }
    }
    // layers the scene no longer has leave the page, and keep their pixels
    for (const [index, layer] of this.fabrum.layers.entries()) {
      if (layer && !used.has(index)) layer.canvas?.remove?.();
    }
    if (hadFocus && doc.activeElement !== hadFocus && hadFocus.isConnected !== false) hadFocus.focus({ preventScroll: true });
    this.quiet = false;
    return blank;
  }

  // ---- pointer routing ----

  /** The control that `node` is in, or null: the host, a canvas, or the empty space of a scroll view. */
  owner(node) {
    for (let n = node; n && n !== this.host; n = n.parentNode) {
      const rec = this.byElement.get(n);
      if (rec) return rec.kind === "scroll_view" ? null : rec;
    }
    return null;
  }

  /**
   * Whether drawn content is over `node` at the client point: a canvas layer
   * above it, in its parent, that has something drawn there. Such a point is
   * the module's, not the control's.
   */
  drawnAbove(node, clientX, clientY) {
    for (let n = node; n && n !== this.host; n = n.parentNode) {
      const parent = n.parentNode;
      if (!parent) break;
      const z = Number(n.style?.zIndex ?? 0);
      for (const sibling of parent.children) {
        if (sibling === n || sibling.dataset?.fabrumLayer === undefined) continue;
        if (Number(sibling.style.zIndex) <= z) continue;
        const rect = sibling.getBoundingClientRect();
        if (this.fabrum.layerHits(Number(sibling.dataset.fabrumLayer), clientX - rect.left, clientY - rect.top)) return true;
      }
    }
    return false;
  }

  // ---- theme ----

  /** The system colors and control metrics, as the module's `Theme`. */
  theme() {
    if (!this.themeCache) this.themeCache = this.readTheme();
    return this.themeCache;
  }

  cssColor(value, fallback) {
    const probe = this.themeProbe ?? (this.themeProbe = this.doc.createElement("div"));
    if (!probe.parentNode) this.probeRoot.appendChild(probe);
    probe.style.color = "";
    probe.style.color = value;
    const computed = this.win?.getComputedStyle?.(probe)?.color ?? "";
    const m = /rgba?\(\s*([\d.]+)[ ,]+([\d.]+)[ ,]+([\d.]+)(?:\s*[,/]\s*([\d.]+%?))?\s*\)/.exec(computed);
    if (!m) return fallback;
    const alpha = m[4] === undefined ? 1 : m[4].endsWith("%") ? parseFloat(m[4]) / 100 : Number(m[4]);
    return [Math.round(Number(m[1])), Math.round(Number(m[2])), Math.round(Number(m[3])), Math.round(alpha * 255)];
  }

  readTheme() {
    const dark = this.win?.matchMedia?.("(prefers-color-scheme: dark)")?.matches ?? false;
    const text = this.cssColor("CanvasText", dark ? [236, 236, 236, 255] : [28, 28, 30, 255]);
    const bg = this.cssColor("Canvas", dark ? [30, 30, 30, 255] : [255, 255, 255, 255]);
    const accent = this.cssColor("AccentColor", this.cssColor("Highlight", dark ? [77, 163, 255, 255] : [0, 102, 214, 255]));
    const field = this.cssColor("Field", bg);
    const alpha = (c, a) => [c[0], c[1], c[2], a];
    const pack = (c) => (c[0] | (c[1] << 8) | (c[2] << 16) | (c[3] << 24)) >>> 0;
    const buttonHeight = this.measureSpec({ kind: "button", title: "Mg", enabled: true, isDefault: false }, -1, -1)[1];
    this.setBackground(`rgb(${bg[0]},${bg[1]},${bg[2]})`);
    return {
      colors: [accent, text, alpha(text, 150), bg, field, alpha(text, 30), alpha(accent, 110)].map(pack),
      fontSize: 14,
      controlHeight: buttonHeight > 0 ? buttonHeight : 28,
      flags: (dark ? 1 : 0) | 2,
    };
  }

  /** Reads the theme again after the system's color scheme changed. */
  refreshTheme() {
    this.themeCache = null;
    this.themeGeneration += 1;
    for (const rec of this.records.values()) rec.measured = null;
    this.textSizes.clear();
    this.fabrum.themeChanged?.();
  }

  /** Takes the listeners off the page (the system's color scheme) and the controls out of the host. */
  dispose() {
    if (this.themeQuery) {
      if (this.themeQuery.removeEventListener) this.themeQuery.removeEventListener("change", this.themeListener);
      else this.themeQuery.removeListener?.(this.themeListener);
      this.themeQuery = null;
    }
    this.removeCopy?.();
    for (const rec of this.records.values()) rec.el?.remove();
    this.records.clear();
    this.byElement.clear();
    this.probeRoot.remove();
    this.style.remove();
  }

  watchTheme() {
    const query = this.win?.matchMedia?.("(prefers-color-scheme: dark)");
    if (!query) return;
    const change = () => this.refreshTheme();
    this.themeListener = change;
    if (query.addEventListener) query.addEventListener("change", change);
    else query.addListener?.(change);
    this.themeQuery = query;
  }
}
