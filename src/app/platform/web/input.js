// input.js: inline text entry and the window's geometry for drawn content.
//
// Two parts, both for the page side of fabrum's web platform:
//
//   - `InlineText` edits the drawn text editor that has focus (a drawn text
//     field or `app.drawn.textEditor`) with a hidden `<textarea>`, the
//     mirror. The mirror holds the editor's text and selection, and sits at
//     the drawn caret. The browser gives it the on-screen keyboard, an input
//     method, autocorrect and the predictive bar. What the user does to the
//     mirror goes back to the module as `fabrum_text_edit` calls (commit,
//     pre-edit, replace, select, command), and the module's text and
//     selection go to the mirror after each frame.
//   - `watchViewport` gives the module the safe area (`env(safe-area-inset-*)`)
//     and follows `visualViewport`, so the app lays out in the part of the
//     page that the on-screen keyboard leaves.
//
// The module is the source of truth. The mirror holds a copy, and a change of
// the mirror is a request: the next frame writes the editor's real text back.
// Offsets that cross the boundary are UTF-8 bytes; the mirror's are UTF-16
// units, and `Utf` converts them.

const KIND = { commit: 0, preedit: 1, replace: 2, select: 3, command: 4 };
const COMMAND = { newline: 0, lineBreak: 1, undo: 2, redo: 3 };
const NO_OFFSET = 0xffffffff;
const RECORD_VERSION = 1;
const HEADER = 44;

const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** Conversions between UTF-16 units of a JS string and bytes of its UTF-8. */
export const Utf = {
  /** The number of UTF-8 bytes of the first `units` UTF-16 units of `text`. */
  bytes(text, units) {
    return encoder.encode(text.slice(0, units)).length;
  },
  /** The number of UTF-16 units that the first `bytes` bytes of the UTF-8 of `text` take. */
  units(text, bytes) {
    return decoder.decode(encoder.encode(text).subarray(0, bytes)).length;
  },
};

/**
 * The part of two strings that differs: the range `[from, to)` of `before`
 * that became `inserted`. A change in the middle of repeated characters is
 * placed as early as possible; the selection that follows an edit fixes the
 * caret.
 */
export function diff(before, after) {
  let prefix = 0;
  const limit = Math.min(before.length, after.length);
  while (prefix < limit && before.charCodeAt(prefix) === after.charCodeAt(prefix)) prefix++;
  let suffix = 0;
  while (suffix < limit - prefix && before.charCodeAt(before.length - 1 - suffix) === after.charCodeAt(after.length - 1 - suffix)) suffix++;
  // do not split a surrogate pair
  const isLow = (code) => code >= 0xdc00 && code <= 0xdfff;
  if (prefix > 0 && prefix < before.length && isLow(before.charCodeAt(prefix))) prefix--;
  if (suffix > 0 && isLow(before.charCodeAt(before.length - suffix))) suffix--;
  return { from: prefix, to: before.length - suffix, inserted: after.slice(prefix, after.length - suffix) };
}

/**
 * Whether the mirror owns a key, so that the browser edits it and the
 * module does not see the key: typed characters and Backspace and Delete.
 * Everything else (arrows, Enter, Tab, Escape, shortcuts) goes to the module.
 */
export function mirrorOwnsKey(event) {
  if (event.isComposing || event.keyCode === 229) return true;
  if (event.ctrlKey || event.metaKey) return false;
  const key = event.key;
  if (key === "Unidentified" || key === "Process" || key === "Dead") return true;
  if (event.altKey && (key === "Backspace" || key === "Delete")) return false;
  // Alt that leaves the letter as it is (Windows, Linux) is a shortcut; Option on a Mac makes
  // another character (`ß` for S), and that is text
  if (event.altKey && event.code && (event.code === `Key${key.toUpperCase()}` || event.code === `Digit${key}`)) return false;
  if (key === "Backspace" || key === "Delete") return true;
  return [...key].length === 1;
}

const MIRROR_STYLE = [
  "position:absolute",
  "margin:0",
  "padding:0",
  "border:0",
  "outline:none",
  "background:transparent",
  "color:transparent",
  "caret-color:transparent",
  "resize:none",
  "overflow:hidden",
  "white-space:pre",
  // the page does not zoom on focus when the font is 16 pixels or more
  "font-size:16px",
  "line-height:1.2",
  "width:2px",
  "opacity:0.01",
  "pointer-events:none",
  "z-index:0",
  // the host does not select text, and Safari then does not edit
  "user-select:text",
  "-webkit-user-select:text",
  "-webkit-touch-callout:default",
  "touch-action:none",
].join(";");

export class InlineText {
  /**
   * `fabrum` is the host (`Fabrum`). `host` is the element that the mirror
   * goes into. `focusHost()` gives the keyboard back to the host.
   */
  constructor({ fabrum, host, focusHost }) {
    this.fabrum = fabrum;
    this.host = host;
    this.doc = host.ownerDocument;
    this.focusHost = focusHost;
    this.mirror = null;
    /** The client (see `read`) that the mirror shows, or null. */
    this.client = null;
    /** The mirror's text as the module has it: the base of diffs. */
    this.value = "";
    /** The selection of the module, as `[anchor, head]` in UTF-8 bytes. */
    this.selection = [0, 0];
    this.composing = false;
    /** The mirror's selection when a composition began, in UTF-16 units. */
    this.compositionRange = null;
    /** The element ID whose mirror the user dismissed (blur), until a tap. */
    this.released = null;
    this.blurring = false;
    this.syncing = false;
    this.listening = false;
    this.onSelectionChange = () => this.selectionChanged();
  }

  /** Whether the module has the exports of inline text entry. */
  static supported(fabrum) {
    const x = fabrum.exports;
    return !!(x && x.fabrum_text_client && x.fabrum_text_edit);
  }

  /** Whether `element` is the mirror. */
  owns(element) {
    return !!element && element === this.mirror;
  }

  /** Whether the mirror has the keyboard. */
  focused() {
    return !!this.mirror && this.doc.activeElement === this.mirror;
  }

  /** The focused drawn text editor as the module's last frame shows it, or null. */
  read() {
    const x = this.fabrum.exports;
    const scratch = x.fabrum_scratch();
    const cap = 256;
    let need = x.fabrum_text_client(scratch, cap);
    if (need === 0) return null;
    let bytes;
    if (need <= cap) {
      bytes = new Uint8Array(this.fabrum.memory.buffer, scratch, need).slice();
    } else {
      const ptr = x.fabrum_alloc(need);
      if (!ptr) return null;
      try {
        need = x.fabrum_text_client(ptr, need);
        bytes = new Uint8Array(this.fabrum.memory.buffer, ptr, need).slice();
      } finally {
        x.fabrum_free(ptr, need);
      }
    }
    const view = new DataView(bytes.buffer);
    if (view.getUint32(0, true) !== RECORD_VERSION) return null;
    const flags = view.getUint32(4, true);
    const length = view.getUint32(40, true);
    return {
      id: `${view.getUint32(8, true)}:${view.getUint32(12, true)}`,
      singleLine: (flags & 1) !== 0,
      secure: (flags & 2) !== 0,
      composing: (flags & 4) !== 0,
      x: view.getFloat32(16, true),
      y: view.getFloat32(20, true),
      width: view.getFloat32(24, true),
      height: view.getFloat32(28, true),
      anchor: view.getUint32(32, true),
      head: view.getUint32(36, true),
      text: decoder.decode(bytes.subarray(HEADER, HEADER + length)),
    };
  }

  makeMirror() {
    const area = this.doc.createElement("textarea");
    area.setAttribute("aria-hidden", "true");
    area.setAttribute("data-fabrum-input", "");
    area.tabIndex = -1;
    area.setAttribute("autocomplete", "off");
    area.setAttribute("wrap", "off");
    area.setAttribute("rows", "1");
    area.style.cssText = MIRROR_STYLE;
    area.addEventListener("beforeinput", (e) => this.beforeInput(e));
    area.addEventListener("input", () => this.input());
    area.addEventListener("compositionstart", () => this.compositionStart());
    area.addEventListener("compositionupdate", (e) => this.compositionUpdate(e));
    area.addEventListener("compositionend", (e) => this.compositionEnd(e));
    area.addEventListener("select", () => this.selectionChanged());
    area.addEventListener("keyup", (e) => {
      this.selectionChanged();
      if (mirrorOwnsKey(e)) e.stopPropagation();
    });
    area.addEventListener("keydown", (e) => {
      // the host's handler gets the keys that the mirror does not own
      if (mirrorOwnsKey(e)) e.stopPropagation();
    });
    area.addEventListener("blur", () => {
      if (this.blurring || !this.client) return;
      // the user hid the keyboard: do not take it back until the next tap
      this.released = this.client.id;
      this.endComposition(false);
    });
    this.host.appendChild(area);
    return area;
  }

  listen() {
    if (this.listening) return;
    this.listening = true;
    this.doc.addEventListener?.("selectionchange", this.onSelectionChange);
  }

  /**
   * Brings the mirror in line with the module's focused editor: makes it,
   * places it, writes its text and selection when they differ, and gives it
   * the keyboard. Without a focused editor, it takes the keyboard away.
   * `gesture` is true in the handler of a tap, where iOS shows the keyboard.
   */
  sync(gesture = false) {
    if (this.syncing) return;
    this.syncing = true;
    try {
      this.apply(this.read(), gesture);
    } finally {
      this.syncing = false;
    }
  }

  apply(client, gesture) {
    if (!client) {
      this.client = null;
      this.released = null;
      if (this.mirror) this.release();
      return;
    }
    const changedEditor = !this.client || this.client.id !== client.id;
    // a composition belongs to the editor that began it: end it before another editor shows
    if (changedEditor && this.composing) {
      this.endComposition(false);
      if (this.mirror) this.mirror.blur?.();
    }
    this.client = client;
    if (changedEditor) {
      this.released = this.released === client.id ? client.id : null;
      this.compositionRange = null;
    }
    if (gesture) this.released = null;
    if (!this.mirror) {
      this.mirror = this.makeMirror();
      this.listen();
    }
    const area = this.mirror;
    area.style.left = `${client.x}px`;
    area.style.top = `${client.y}px`;
    area.style.height = `${Math.max(client.height, 1)}px`;
    area.setAttribute("enterkeyhint", client.singleLine ? "done" : "enter");
    if (client.secure) {
      area.setAttribute("autocorrect", "off");
      area.setAttribute("autocapitalize", "off");
      area.setAttribute("spellcheck", "false");
    } else {
      area.removeAttribute("autocorrect");
      area.removeAttribute("autocapitalize");
      area.setAttribute("spellcheck", "true");
    }
    // a composition in progress belongs to the browser until it ends
    if (!this.composing) {
      if (area.value !== client.text) area.value = client.text;
      this.value = client.text;
      this.selection = [client.anchor, client.head];
      const a = Utf.units(client.text, client.anchor);
      const h = Utf.units(client.text, client.head);
      const start = Math.min(a, h);
      const end = Math.max(a, h);
      const direction = h < a ? "backward" : "forward";
      if (area.selectionStart !== start || area.selectionEnd !== end || (start !== end && area.selectionDirection !== direction)) {
        area.setSelectionRange(start, end, direction);
      }
    }
    if (!this.focused() && this.released !== client.id) {
      this.blurring = false;
      area.focus({ preventScroll: true });
    }
  }

  /** A tap ended on the host: the module's frame for it runs now, so the mirror can take the keyboard in the tap. */
  tap() {
    this.released = null;
    this.fabrum.flush();
    this.sync();
  }

  /** Takes the mirror out: the keyboard goes back to the host. */
  release() {
    const area = this.mirror;
    const had = this.focused();
    this.composing = false;
    this.compositionRange = null;
    this.value = "";
    this.blurring = true;
    try {
      area.remove();
    } finally {
      this.blurring = false;
    }
    this.mirror = null;
    if (had) this.focusHost?.();
  }

  dispose() {
    this.doc.removeEventListener?.("selectionchange", this.onSelectionChange);
    this.listening = false;
    if (this.mirror) {
      this.mirror.remove();
      this.mirror = null;
    }
  }

  // ---- what the user does to the mirror ----

  edit(kind, a = 0, b = 0, text = "") {
    return this.fabrum.textEdit(KIND[kind], a, b, text);
  }

  beforeInput(event) {
    if (this.composing || event.isComposing) return;
    switch (event.inputType) {
      case "insertParagraph":
        event.preventDefault();
        this.edit("command", COMMAND.newline);
        break;
      case "insertLineBreak":
        event.preventDefault();
        this.edit("command", COMMAND.lineBreak);
        break;
      case "historyUndo":
        event.preventDefault();
        this.edit("command", COMMAND.undo);
        break;
      case "historyRedo":
        event.preventDefault();
        this.edit("command", COMMAND.redo);
        break;
    }
  }

  /** An edit that is not a composition: autocorrect, a replacement, Backspace, a paste. */
  input() {
    if (this.composing || !this.mirror) return;
    const area = this.mirror;
    const before = this.value;
    const after = area.value;
    if (before === after) {
      this.selectionChanged();
      return;
    }
    const { from, to, inserted } = diff(before, after);
    const start = Utf.bytes(before, from);
    const end = Utf.bytes(before, to);
    this.value = after;
    if (from === to && inserted !== "") {
      // typing: at the caret it is one undo group
      if (this.selection[0] !== start || this.selection[1] !== start) this.edit("select", start, start);
      this.edit("commit", 0, 0, inserted);
    } else {
      this.edit("replace", start, end, inserted);
    }
    // the editor puts the caret after the new text; the mirror may differ
    const caret = start + encoder.encode(inserted).length;
    this.selection = [caret, caret];
    this.selectionChanged();
  }

  /** Sends the mirror's selection when it is not the module's. */
  selectionChanged() {
    const area = this.mirror;
    if (!area || this.composing || this.syncing || this.doc.activeElement !== area) return;
    if (area.value !== this.value) return;
    const start = area.selectionStart ?? 0;
    const end = area.selectionEnd ?? start;
    const backward = area.selectionDirection === "backward";
    const a = Utf.bytes(this.value, backward ? end : start);
    const h = Utf.bytes(this.value, backward ? start : end);
    if (a === this.selection[0] && h === this.selection[1]) return;
    this.selection = [a, h];
    this.edit("select", a, h);
  }

  compositionStart() {
    this.composing = true;
    const area = this.mirror;
    this.compositionRange = area ? [area.selectionStart ?? 0, area.selectionEnd ?? 0] : null;
  }

  compositionUpdate(event) {
    if (!this.composing) this.compositionStart();
    this.edit("preedit", NO_OFFSET, NO_OFFSET, event.data ?? "");
  }

  compositionEnd(event) {
    if (!this.composing) return;
    this.endComposition(true, event.data ?? "");
  }

  /** The composition is over: `commit` says whether its text goes in. */
  endComposition(commit, data = "") {
    if (!this.composing) return;
    this.composing = false;
    const range = this.compositionRange;
    this.compositionRange = null;
    if (!commit || data === "") {
      this.edit("preedit", NO_OFFSET, NO_OFFSET, "");
      // the browser dropped the text: the module's text is still the base
      if (this.mirror && this.mirror.value !== this.value) this.mirror.value = this.value;
      return;
    }
    // the text that the browser's mirror holds now; later events are diffs against it
    const [from, to] = range ?? [this.mirror.selectionStart, this.mirror.selectionEnd];
    this.edit("commit", 0, 0, data);
    this.value = this.value.slice(0, from) + data + this.value.slice(to);
    const caret = Utf.bytes(this.value, from + data.length);
    this.selection = [caret, caret];
  }
}

// ---- the window's geometry ----

/**
 * The insets of the window that something else covers, in CSS pixels, from
 * `env(safe-area-inset-*)`. The page can raise them with the custom
 * properties `--fabrum-safe-top`, `--fabrum-safe-right`, `--fabrum-safe-bottom`
 * and `--fabrum-safe-left` (for a test, or a page that has its own bars).
 */
function makeSafeAreaProbe(doc, host) {
  const probe = doc.createElement("div");
  const side = (name) => `max(env(safe-area-inset-${name}, 0px), var(--fabrum-safe-${name}, 0px))`;
  probe.setAttribute("aria-hidden", "true");
  probe.style.cssText = `position:absolute;left:0;top:0;width:0;height:0;visibility:hidden;pointer-events:none;overflow:hidden;padding:${side("top")} ${side("right")} ${side("bottom")} ${side("left")}`;
  host.appendChild(probe);
  return probe;
}

/**
 * Gives the module the safe area, and follows `visualViewport`: when the
 * on-screen keyboard covers the bottom of the page, the host gets the height
 * of the visible part, so the app lays out in it. The module scrolls the
 * focused element into view after the new size (see `Runtime.revealFocus`).
 *
 * A browser that resizes the layout viewport itself (Chrome Android with
 * `interactive-widget=resizes-content`) leaves nothing to take off: the
 * visual viewport then equals the layout viewport.
 *
 * Returns `{ update(), dispose() }`. `update` reads everything again.
 */
export function watchViewport({ fabrum, host, win = host.ownerDocument.defaultView }) {
  const doc = host.ownerDocument;
  const probe = makeSafeAreaProbe(doc, host);
  const original = { height: host.style.height, transform: host.style.transform };
  let keyboard = false;
  let inset = 0;
  // only a host that fills the window to its bottom edge follows the keyboard: one inside
  // a page keeps its own size (the page can use `visualViewport` itself)
  let fills = true;

  const number = (v) => {
    const n = parseFloat(v);
    return Number.isFinite(n) ? n : 0;
  };

  const update = () => {
    const vv = win.visualViewport;
    let top = 0;
    let covered = 0;
    if (vv && !(vv.scale > 1.01)) {
      const layoutHeight = win.innerHeight;
      covered = Math.max(0, layoutHeight - vv.height - vv.offsetTop);
      top = vv.offsetTop;
    }
    if (!keyboard) {
      const rect = host.getBoundingClientRect();
      fills = rect.top <= 2 && rect.bottom >= win.innerHeight - 2;
    }
    // a small difference is a toolbar of the browser, not a keyboard
    const shown = fills && (covered > 80 || (covered > 0 && top > 0));
    if (shown) {
      host.style.height = `${Math.max(0, win.visualViewport.height)}px`;
      host.style.transform = top > 0 ? `${original.transform ? `${original.transform} ` : ""}translateY(${top}px)` : original.transform;
    } else if (keyboard) {
      host.style.height = original.height;
      host.style.transform = original.transform;
    }
    keyboard = shown;
    inset = shown ? covered : 0;
    const style = win.getComputedStyle(probe);
    // the home indicator is under the keyboard when it shows
    fabrum.setSafeArea(number(style.paddingTop), number(style.paddingRight), shown ? 0 : number(style.paddingBottom), number(style.paddingLeft));
  };

  const vv = win.visualViewport;
  vv?.addEventListener("resize", update);
  vv?.addEventListener("scroll", update);
  win.addEventListener("resize", update);
  win.addEventListener("orientationchange", update);
  update();
  return {
    update,
    /** How many points of the page the keyboard covers. */
    get inset() {
      return inset;
    },
    dispose() {
      vv?.removeEventListener("resize", update);
      vv?.removeEventListener("scroll", update);
      win.removeEventListener("resize", update);
      win.removeEventListener("orientationchange", update);
      probe.remove();
      host.style.height = original.height;
      host.style.transform = original.transform;
    },
  };
}
