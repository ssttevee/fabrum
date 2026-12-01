// The accessibility mirror of the web platform.
//
// Drawn content (canvas) has no DOM that assistive technology can read. The
// module builds an accessibility tree of it each frame and sends the changes
// here (`a11y_update`, the format is in `wire.zig`). The mirror keeps a DOM
// subtree of the tree: elements with ARIA roles, labels and states, inside
// the host element, placed at the frames of the nodes. The elements are
// visually hidden (transparent, never `display:none` or `visibility:hidden`)
// and do not take pointer events, so that the canvas keeps the pointer.
//
// Focus: a focusable node has an element with `tabindex="-1"`. When the
// module's focus moves, the mirror moves DOM focus to the element, so a
// screen reader and the keyboard agree. Tab belongs to the module (see
// `exitFocus`). A click, a focus or a key on a mirror element goes back to the
// module as an action.
//
// Units that the page already shows as DOM (the rich text of the web
// platform) are not mirrored. The module marks them (`dom_text` of a node).
// `isDomOwned(id)` can name more, by node ID (a BigInt).

/** The roles of a node, in the order of `a11y.Role`. */
export const ROLES = [
  "none",
  "group",
  "text",
  "heading",
  "image",
  "button",
  "link",
  "checkbox",
  "switch",
  "radio",
  "slider",
  "progress",
  "text_input",
  "spin_button",
  "popup_button",
  "list",
  "list_item",
  "tab",
  "dialog",
  "menu",
  "menu_item",
  "native",
];

/** The actions of a node, in the order of `a11y.ActionKind`. */
export const ACTIONS = { press: 0, focus: 1, increment: 2, decrement: 3, setValue: 4, scrollIntoView: 5 };

/** The bits of a node's flags. */
const FLAG = {
  checkedPresent: 0,
  checked: 1,
  selectedPresent: 2,
  selected: 3,
  expandedPresent: 4,
  expanded: 5,
  disabled: 6,
  busy: 7,
  focusable: 8,
  focused: 9,
  native: 10,
  indexPresent: 11,
  countPresent: 12,
  link: 13,
  domText: 14,
};

/** The ARIA role of each role, or null for none. A native placeholder has no role. */
const ARIA = {
  none: null,
  group: "group",
  text: null,
  heading: "heading",
  image: "img",
  button: "button",
  link: "link",
  checkbox: "checkbox",
  switch: "switch",
  radio: "radio",
  slider: "slider",
  progress: "progressbar",
  text_input: "textbox",
  spin_button: "spinbutton",
  popup_button: "button",
  list: "list",
  list_item: "listitem",
  tab: "tab",
  dialog: "dialog",
  menu: "menu",
  menu_item: "menuitem",
  native: null,
};

/** The roles whose name is their text, shown as the element's content. */
const CONTENT = new Set(["text", "heading", "button", "link", "checkbox", "switch", "radio", "tab", "menu_item"]);

/** The visually hidden style of the elements: transparent, still in the accessibility tree. */
const HIDDEN = "position:absolute;margin:0;padding:0;border:0;overflow:hidden;opacity:0;pointer-events:none;font:10px sans-serif;line-height:1;white-space:pre;";

const id64 = (lo, hi) => BigInt(lo) | (BigInt(hi) << 32n);
const lowWord = (id) => Number(id & 0xffffffffn);
const highWord = (id) => Number(id >> 32n);

/** Reads a batch of the wire format into `{ focused, removed, nodes }`. IDs are BigInt. */
export function readBatch(view, decoder) {
  let at = 0;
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
  const f64 = () => {
    const v = view.getFloat64(at, true);
    at += 8;
    return v;
  };
  const id = () => {
    const lo = u32();
    return id64(lo, u32());
  };
  const str = () => {
    const len = u32();
    const text = decoder.decode(new Uint8Array(view.buffer, view.byteOffset + at, len));
    at += (len + 3) & ~3;
    return text;
  };
  const version = u32();
  if (version !== 1) throw new Error(`fabrum a11y: unknown batch version ${version}`);
  const focused = id();
  const removed = [];
  for (let n = u32(); n > 0; n--) removed.push(id());
  const nodes = [];
  for (let n = u32(); n > 0; n--) {
    const node = { id: id(), parent: id(), prev: id() };
    node.role = ROLES[u32()] ?? "group";
    const flags = u32();
    const has = (bit) => (flags & (1 << FLAG[bit])) !== 0;
    node.checked = has("checkedPresent") ? has("checked") : null;
    node.selected = has("selectedPresent") ? has("selected") : null;
    node.expanded = has("expandedPresent") ? has("expanded") : null;
    node.disabled = has("disabled");
    node.busy = has("busy");
    node.focusable = has("focusable");
    node.focused = has("focused");
    node.actions = u32();
    node.frame = { x: f32(), y: f32(), w: f32(), h: f32() };
    node.level = u32();
    const index = u32();
    const count = u32();
    node.index = has("indexPresent") ? index : null;
    node.count = has("countPresent") ? count : null;
    const native = id();
    node.native = has("native") ? native : null;
    const link = u32();
    node.link = has("link") ? link : null;
    node.domText = has("domText");
    node.label = str();
    const kind = u32();
    node.value = kind === 1 ? { text: str() } : kind === 2 ? { now: f64(), min: f64(), max: f64(), step: f64() } : null;
    nodes.push(node);
  }
  return { focused, removed, nodes };
}

export class A11yMirror {
  /**
   * `fabrum` is the host (`press` and other actions go to `a11yAction`);
   * `controls` (optional) maps native placeholders to the DOM controls.
   */
  constructor({ doc, host, fabrum, controls = null, isDomOwned = () => false }) {
    this.doc = doc;
    this.host = host;
    this.fabrum = fabrum;
    this.controls = controls;
    this.isDomOwned = isDomOwned;
    /** The entries by node ID: `{ el, holder, node, children, attrs, skipped }`. */
    this.entries = new Map();
    this.focusedId = 0n;
    /** While true, focus events of the mirror's own moves are not reported. */
    this.syncing = false;
    this.root = doc.createElement("div");
    this.root.setAttribute("data-fabrum-a11y", "");
    this.root.style.cssText = `${HIDDEN}left:0;top:0;width:100%;height:100%;`;
    host.appendChild(this.root);
  }

  /** Applies a batch: elements for the added nodes, new props for the changed, none for the removed. */
  apply(batch) {
    for (const id of batch.removed) this.drop(id);
    const frames = [];
    for (const node of batch.nodes) {
      const entry = this.upsert(node);
      if (entry) frames.push(entry);
    }
    // a frame is relative to the parent's, so a node whose frame changed moves its children
    const placed = new Set();
    for (const entry of frames) {
      this.place(entry);
      placed.add(entry);
      for (const child of entry.children) {
        const c = this.entries.get(child);
        if (c && !placed.has(c)) this.place(c);
      }
    }
    this.syncFocus(batch.focused);
  }

  /** The whole mirror again, from a batch that has every node. */
  reset() {
    for (const id of [...this.entries.keys()]) this.drop(id);
  }

  dispose() {
    this.reset();
    this.root.remove();
  }

  drop(id) {
    const entry = this.entries.get(id);
    if (!entry) return;
    this.entries.delete(id);
    entry.el.remove();
    const parent = this.entries.get(entry.node.parent);
    parent?.children.delete(id);
  }

  upsert(node) {
    let entry = this.entries.get(node.id);
    // DOM text (rich text on the web) is read from the page already
    const skipped = node.domText || this.isDomOwned(node.id) || (this.entries.get(node.parent)?.skipped ?? false);
    if (skipped) {
      if (entry) this.drop(node.id);
      // still known, so that its children are skipped too
      this.entries.set(node.id, { el: this.doc.createElement("span"), holder: null, node, children: new Set(), attrs: new Set(), skipped: true });
      return null;
    }
    if (entry?.skipped) {
      this.entries.delete(node.id);
      entry = undefined;
    }
    if (!entry) {
      const el = this.doc.createElement("div");
      el.style.cssText = HIDDEN;
      entry = { el, holder: null, node, children: new Set(), attrs: new Set(), skipped: false };
      this.entries.set(node.id, entry);
      this.listen(entry);
    }
    const oldParent = entry.node.parent;
    if (oldParent !== node.parent) this.entries.get(oldParent)?.children.delete(node.id);
    entry.node = node;
    this.describe(entry);
    const parent = node.parent === 0n ? null : this.entries.get(node.parent);
    parent?.children.add(node.id);
    const parentEl = parent ? parent.el : this.root;
    // the sibling before it that has an element: a skipped one (DOM text) has none
    let before = null;
    for (let id = node.prev; id !== 0n; ) {
      const e = this.entries.get(id);
      if (!e) break;
      if (!e.skipped) {
        before = e;
        break;
      }
      id = e.node.prev;
    }
    // the first slot is after the parent's own text
    const first = parent?.holder ? parent.holder.nextSibling : parentEl.firstChild;
    const ref = before ? before.el.nextSibling : first;
    if (ref !== entry.el) parentEl.insertBefore(entry.el, ref);
    return entry;
  }

  /** Sets the element's frame, in the parent's coordinates. */
  place(entry) {
    const { frame, parent } = entry.node;
    const up = parent === 0n ? null : this.entries.get(parent);
    const origin = up && !up.skipped ? up.node.frame : { x: 0, y: 0 };
    const style = entry.el.style;
    style.left = `${frame.x - origin.x}px`;
    style.top = `${frame.y - origin.y}px`;
    style.width = `${Math.max(frame.w, 0)}px`;
    style.height = `${Math.max(frame.h, 0)}px`;
  }

  /** The role, name, value and states of the node, as ARIA. */
  describe(entry) {
    const { el, node } = entry;
    const attrs = new Set();
    const set = (name, value) => {
      if (value === null || value === undefined) return;
      el.setAttribute(name, String(value));
      attrs.add(name);
    };
    const aria = ARIA[node.role];
    set("role", aria);
    set("data-fabrum-role", node.role);
    if (node.role === "heading") set("aria-level", node.level || 2);
    if (node.checked !== null) set("aria-checked", node.checked);
    if (node.selected !== null) set("aria-selected", node.selected);
    if (node.expanded !== null) set("aria-expanded", node.expanded);
    if (node.disabled) set("aria-disabled", true);
    if (node.busy) set("aria-busy", true);
    if (node.count !== null && node.index !== null) {
      set("aria-setsize", node.count);
      set("aria-posinset", node.index + 1);
    } else if (node.count !== null && node.role === "list") {
      // a virtual list: the total, though only the rows near the view are here
      set("aria-rowcount", node.count);
    }
    if (node.role === "dialog") set("aria-modal", true);
    if (node.role === "popup_button") set("aria-haspopup", "menu");
    const number = node.value && "now" in node.value ? node.value : null;
    if (number) {
      set("aria-valuenow", number.now);
      set("aria-valuemin", number.min);
      set("aria-valuemax", number.max);
    }
    let content = "";
    let name = "";
    if (node.role === "text_input") {
      // the value is the content of a text box; the label is its name
      content = node.value && "text" in node.value ? node.value.text : "";
      name = node.label;
    } else if (node.role === "popup_button") {
      const shown = node.value && "text" in node.value ? node.value.text : "";
      name = node.label && shown ? `${node.label}, ${shown}` : node.label || shown;
    } else if (CONTENT.has(node.role)) {
      content = node.label;
    } else {
      name = node.label;
    }
    if (name) set("aria-label", name);
    if (node.role === "native" && node.native !== null) {
      // the DOM control of the native element is read here, in the order of the tree
      const control = this.controlElement(node.native);
      if (control) {
        if (!control.getAttribute?.("id")) control.setAttribute("id", `fabrum-control-${node.native.toString(16)}`);
        set("aria-owns", control.getAttribute("id"));
      }
    }
    if (node.focusable) set("tabindex", "-1");
    for (const name of entry.attrs) if (!attrs.has(name)) el.removeAttribute(name);
    entry.attrs = attrs;
    this.setContent(entry, content);
  }

  /** The element that holds the node's own text: the first child of its element. */
  setContent(entry, content) {
    if (!content) {
      if (entry.holder) {
        entry.holder.remove();
        entry.holder = null;
      }
      return;
    }
    if (!entry.holder) {
      const holder = this.doc.createElement("span");
      holder.setAttribute("data-fabrum-a11y-text", "");
      entry.holder = holder;
      entry.el.insertBefore(holder, entry.el.firstChild);
    }
    if (entry.holder.textContent !== content) entry.holder.textContent = content;
  }

  controlElement(id) {
    if (!this.controls) return null;
    const lo = lowWord(id);
    const hi = highWord(id);
    for (const rec of this.controls.records.values()) {
      // the page gets signed words from the module
      if (rec.idLo >>> 0 === lo && rec.idHi >>> 0 === hi) return rec.el ?? null;
    }
    return null;
  }

  /** What assistive technology does to an element goes to the module. */
  listen(entry) {
    const { el } = entry;
    const act = (kind, argument = 0) => this.fabrum.a11yAction(lowWord(entry.node.id), highWord(entry.node.id), kind, argument);
    el.addEventListener("click", (event) => {
      if (!(entry.node.actions & (1 << ACTIONS.press))) return;
      // a real click never gets here: the elements take no pointer events
      if (act(ACTIONS.press)) {
        event.preventDefault();
        // the element that pressed has done it: an element around it does not press too
        event.stopPropagation();
      }
    });
    el.addEventListener("focusin", (event) => {
      if (this.syncing || !entry.node.focusable) return;
      if (event.target !== el) return;
      this.focusedId = entry.node.id;
      act(ACTIONS.focus);
    });
  }

  /** Moves DOM focus to the element of the focused node. */
  syncFocus(id) {
    if (id === this.focusedId) return;
    if (id === 0n) {
      this.focusedId = id;
      return;
    }
    const entry = this.entries.get(id);
    if (!entry || entry.skipped) {
      this.focusedId = id;
      return;
    }
    const active = this.doc.activeElement;
    if (active === entry.el) {
      this.focusedId = id;
      return;
    }
    // The mirror takes focus only from the page body, the host and its own elements. Focus
    // that is elsewhere stays there: a dialog, a menu, a field of the page, the hidden text
    // input of a drawn editor (`input.js`) or a DOM control. The id is not recorded, so that
    // the next batch tries again.
    if (active && active !== this.doc.body && active !== this.host && !this.root.contains(active)) return;
    this.focusedId = id;
    this.syncing = true;
    try {
      entry.el.focus({ preventScroll: true });
    } finally {
      this.syncing = false;
    }
  }

  /** The element of a node, or null. For tests and tools. */
  element(id) {
    const entry = this.entries.get(id);
    return entry && !entry.skipped ? entry.el : null;
  }
}

/**
 * Whether the element can take the keyboard by Tab, by its own convention.
 * Elements inside the host are not asked.
 */
function tabbable(el) {
  if (el.disabled || el.hidden) return false;
  if (el.getAttribute?.("aria-hidden") === "true" || el.getAttribute?.("inert") !== null && el.getAttribute?.("inert") !== undefined) return false;
  const tab = el.getAttribute?.("tabindex");
  if (tab !== null && tab !== undefined && tab !== "") return Number(tab) >= 0;
  switch (el.tagName) {
    case "BUTTON":
    case "SELECT":
    case "TEXTAREA":
      return true;
    case "INPUT":
      return el.type !== "hidden";
    case "A":
      return el.hasAttribute?.("href") ?? false;
    default:
      return false;
  }
}

/**
 * Gives the keyboard to what is around the host: the next element after
 * it that Tab reaches (or the one before it, for Shift-Tab), as the browser
 * would if the host were one element. If there is none, focus leaves the
 * page's elements and the browser's own Tab goes on. Returns whether focus
 * moved to an element. Used when drawn focus is at the end of the Tab order
 * (`Runtime.focusWraps`).
 */
export function exitFocus(host, forward) {
  const doc = host.ownerDocument;
  const before = [];
  const after = [];
  let seen = false;
  const walk = (node) => {
    for (const child of node.children) {
      if (child === host) {
        seen = true;
        continue;
      }
      if (tabbable(child)) (seen ? after : before).push(child);
      walk(child);
    }
  };
  walk(doc.body ?? doc.documentElement ?? doc.root);
  // the first element that takes focus: one that does not (it is hidden, or inside
  // something inert) is passed over
  const candidates = forward ? after : before.reverse();
  for (const target of candidates) {
    target.focus();
    if (doc.activeElement === target) return true;
  }
  doc.activeElement?.blur?.();
  return false;
}
