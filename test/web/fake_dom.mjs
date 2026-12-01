// A small fake DOM for testing fabrum's DOM controls in Node, with no
// dependencies. It has what `controls.js` uses: elements with children,
// attributes, a style object, event listeners with bubbling, focus, and a
// deterministic `getBoundingClientRect`. It is not a browser: it does no
// layout and no CSS.

export class FakeEvent {
  constructor(type, init = {}) {
    this.type = type;
    this.bubbles = init.bubbles ?? true;
    this.defaultPrevented = false;
    Object.assign(this, init);
  }
  preventDefault() {
    this.defaultPrevented = true;
  }
  stopPropagation() {
    this.stopped = true;
  }
}

export class FakeElement {
  constructor(doc, tag) {
    this.ownerDocument = doc;
    this.tagName = tag.toUpperCase();
    this.parentNode = null;
    this.children = [];
    this.attributes = new Map();
    this.style = {};
    this.dataset = {};
    this.listeners = new Map();
    this.className = "";
    this._text = "";
    this._value = "";
    this.valueWrites = 0;
    this.checked = false;
    this.disabled = false;
    this.type = tag === "input" ? "text" : tag === "button" ? "submit" : tag;
    this.selectedIndex = tag === "select" ? -1 : 0;
    this.scrollLeft = 0;
    this.scrollTop = 0;
  }

  get firstChild() {
    return this.children[0] ?? null;
  }
  get nextSibling() {
    if (!this.parentNode) return null;
    const siblings = this.parentNode.children;
    return siblings[siblings.indexOf(this) + 1] ?? null;
  }
  get isConnected() {
    let n = this;
    while (n.parentNode) n = n.parentNode;
    return n === this.ownerDocument.root;
  }

  appendChild(node) {
    return this.insertBefore(node, null);
  }
  append(...nodes) {
    for (const n of nodes) this.appendChild(n);
  }
  insertBefore(node, ref) {
    const doc = this.ownerDocument;
    const wasActive = doc.activeElement === node || (doc.activeElement && node.contains(doc.activeElement));
    node.detach();
    const at = ref ? this.children.indexOf(ref) : this.children.length;
    this.children.splice(at < 0 ? this.children.length : at, 0, node);
    node.parentNode = this;
    doc.moves += 1;
    // moving a node takes its focus away, as in a browser
    if (wasActive) doc.activeElement = null;
    return node;
  }
  /** The text of a text node. */
  get data() {
    return this._text;
  }
  set data(v) {
    this._text = String(v);
  }
  /** `CharacterData.replaceData` of a text node. */
  replaceData(offset, count, data) {
    this._text = this._text.slice(0, offset) + data + this._text.slice(offset + count);
  }
  replaceChild(node, old) {
    this.insertBefore(node, old);
    old.remove();
    return old;
  }
  detach() {
    if (!this.parentNode) return;
    const siblings = this.parentNode.children;
    siblings.splice(siblings.indexOf(this), 1);
    this.parentNode = null;
  }
  remove() {
    const doc = this.ownerDocument;
    if (doc.activeElement && this.contains(doc.activeElement)) doc.activeElement = null;
    this.detach();
  }
  contains(node) {
    for (let n = node; n; n = n.parentNode) if (n === this) return true;
    return false;
  }

  set textContent(text) {
    for (const c of this.children) c.parentNode = null;
    this.children = [];
    this._text = text;
  }
  get textContent() {
    return this._text + this.children.map((c) => c.textContent).join("");
  }

  get value() {
    return this._value;
  }
  set value(v) {
    this._value = String(v);
    this.valueWrites += 1;
  }
  get valueAsNumber() {
    return this._value === "" ? NaN : Number(this._value);
  }

  setAttribute(name, value) {
    this.attributes.set(name, String(value));
  }
  getAttribute(name) {
    return this.attributes.get(name) ?? null;
  }
  removeAttribute(name) {
    this.attributes.delete(name);
  }
  hasAttribute(name) {
    return this.attributes.has(name);
  }

  addEventListener(type, fn) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(fn);
  }
  /** Dispatches an event at this element, then up its ancestors if it bubbles. */
  dispatchEvent(event) {
    event.target ??= this;
    for (let n = this; n; n = n.parentNode) {
      for (const fn of n.listeners.get(event.type) ?? []) fn(event);
      if (!event.bubbles || event.stopped) break;
    }
    return !event.defaultPrevented;
  }

  focus() {
    const doc = this.ownerDocument;
    const old = doc.activeElement;
    if (old === this || this.disabled) return;
    if (old) old.dispatchEvent(new FakeEvent("focusout", { relatedTarget: this }));
    doc.activeElement = this;
    this.dispatchEvent(new FakeEvent("focusin", { relatedTarget: old }));
  }
  blur() {
    const doc = this.ownerDocument;
    if (doc.activeElement !== this) return;
    this.dispatchEvent(new FakeEvent("focusout", { relatedTarget: null }));
    doc.activeElement = null;
  }

  /** Sizes by a rule: a width and height in `style` in pixels, else a size from the content. */
  getBoundingClientRect() {
    const px = (v) => (typeof v === "string" && v.endsWith("px") ? parseFloat(v) : null);
    const text = this.textContent;
    const natural = {
      BUTTON: [text.length * 8 + 16, 23],
      INPUT: [150, 21],
      TEXTAREA: [180, 40],
      SELECT: [70, 21],
      PROGRESS: [160, 14],
      LABEL: [text.length * 8 + 22, 17],
      FIELDSET: [120, 17 * Math.max(1, this.children.length)],
      DIV: [text.length * 8, 17],
    }[this.tagName] ?? [0, 0];
    let [w, h] = natural;
    if (/fabrum-spinner/.test(this.className)) [w, h] = [/small/.test(this.className) ? 14 : 20, /small/.test(this.className) ? 14 : 20];
    const max = px(this.style.maxWidth);
    if (max !== null && w > max) {
      // text wraps at 8 pixels for each character, 17 for each line
      const lines = Math.ceil(w / max);
      w = max;
      h = lines * 17;
    }
    w = px(this.style.width) ?? w;
    h = px(this.style.height) ?? h;
    const left = px(this.style.left) ?? 0;
    const top = px(this.style.top) ?? 0;
    return { left, top, right: left + w, bottom: top + h, width: w, height: h, x: left, y: top };
  }
}

/** A canvas: an element with a 2D context supplied by the test. */
export class FakeDocument {
  constructor() {
    this.moves = 0;
    this.activeElement = null;
    this.root = new FakeElement(this, "html");
    this.head = new FakeElement(this, "head");
    this.body = new FakeElement(this, "body");
    this.root.append(this.head, this.body);
    this.colors = {};
    this.scheme = "light";
    this.defaultView = {
      getComputedStyle: (el) => ({ color: this.colors[el.style.color] ?? this.colorOf(el.style.color) }),
      matchMedia: (q) => {
        const query = {
          matches: q.includes("dark") && this.scheme === "dark",
          listeners: [],
          addEventListener: (_, fn) => query.listeners.push(fn),
          removeEventListener: (_, fn) => query.listeners.splice(query.listeners.indexOf(fn), 1),
        };
        this.queries.push(query);
        return query;
      },
    };
    this.queries = [];
    this.docListeners = new Map();
  }
  addEventListener(type, fn) {
    if (!this.docListeners.has(type)) this.docListeners.set(type, []);
    this.docListeners.get(type).push(fn);
  }
  removeEventListener(type, fn) {
    const list = this.docListeners.get(type) ?? [];
    list.splice(list.indexOf(fn), 1);
  }
  listenerCount(type) {
    return (this.docListeners.get(type) ?? []).length;
  }
  /** The color of a CSS system color name, for the current scheme. */
  colorOf(name) {
    const dark = this.scheme === "dark";
    return {
      CanvasText: dark ? "rgb(236, 236, 236)" : "rgb(0, 0, 0)",
      Canvas: dark ? "rgb(30, 30, 30)" : "rgb(255, 255, 255)",
      AccentColor: dark ? "rgb(77, 163, 255)" : "rgb(0, 102, 214)",
      Field: dark ? "rgb(40, 40, 40)" : "rgb(255, 255, 255)",
    }[name] ?? "";
  }
  /** Changes the system's color scheme and tells the listeners. */
  setScheme(scheme) {
    this.scheme = scheme;
    for (const q of this.queries) {
      q.matches = scheme === "dark";
      for (const fn of q.listeners) fn({ matches: q.matches });
    }
  }
  createElement(tag) {
    return new FakeElement(this, tag);
  }
  createTextNode(data) {
    const node = new FakeElement(this, "#text");
    node._text = data;
    node.isText = true;
    return node;
  }
}
