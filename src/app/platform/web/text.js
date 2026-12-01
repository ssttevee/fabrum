// text.js: rich text as DOM text, for fabrum's web platform.
//
// A `native.Spec.rich_text` is one paragraph: a `<div>` with a `<span>` for
// each run and an `<a>` for each link. The browser lays it out, so it also
// owns selection, touch selection handles, find in page and accessibility.
// `controls.js` makes the element (`richTextBuilder`) and reads the record
// (`readRichText`). The record format is `richText` in wire.zig.
//
// Sections: record · CSS of runs · element · measure · copy.

// ---- record ----

const WEIGHTS = [100, 200, 300, 400, 500, 600, 700, 800, 900];
const WRAPS = ["characters", "words", "none"];
const ALIGNS = ["left", "center", "right"];

/** A float from the module's f32, without its binary noise: 1.350000023841858 is 1.35. */
const num = (v) => Math.round(v * 10000) / 10000;

const rgba = (word) => `rgba(${word & 255},${(word >>> 8) & 255},${(word >>> 16) & 255},${((word >>> 24) & 255) / 255})`;

/** The bytes of the next string of a record, in the module's memory (decode them at once). */
function rawStr(r) {
  const len = r.u32();
  const bytes = new Uint8Array(r.view.buffer, r.view.byteOffset + r.at, len);
  r.at += (len + 3) & ~3;
  return bytes;
}

/**
 * Reads a `rich_text` spec after its tag. Run offsets are UTF-8 bytes, so the
 * text is cut by bytes: the result has `pieces` (`{ text, style, link }`, one
 * for each run and for each gap between runs) whose texts join to `text`.
 */
export function readRichText(r) {
  const base = {
    family: r.str(),
    weight: WEIGHTS[r.u32()] ?? 400,
    italic: r.flag(),
    size: num(r.f64()),
    lineHeight: num(r.f64()),
    letterSpacing: num(r.f64()),
    wrap: WRAPS[r.u32()] ?? "words",
    align: ALIGNS[r.u32()] ?? "left",
    color: rgba(r.u32()),
  };
  const selectable = r.flag();
  const hasCopy = r.flag();
  const copyText = r.str();
  const bytes = rawStr(r);
  const decode = (from, to) => r.decoder.decode(bytes.subarray(Math.min(from, bytes.length), Math.min(Math.max(from, to), bytes.length)));
  const pieces = [];
  let at = 0;
  for (let n = r.u32(); n > 0; n--) {
    const start = r.u32();
    const end = r.u32();
    const style = {
      family: r.str(),
      monospace: r.flag(),
      weight: null,
      italic: false,
      size: null,
      color: null,
      background: null,
      underline: false,
      strike: false,
    };
    const hasWeight = r.flag();
    const weight = WEIGHTS[r.u32()] ?? 400;
    if (hasWeight) style.weight = weight;
    style.italic = r.flag();
    const size = r.optional();
    style.size = size === null ? null : num(size);
    const hasColor = r.flag();
    const color = r.u32();
    if (hasColor) style.color = rgba(color);
    const background = r.u32();
    if (background >>> 24 !== 0) style.background = rgba(background);
    style.underline = r.flag();
    style.strike = r.flag();
    const hasLink = r.flag();
    const link = r.u32();
    if (start > at) pieces.push({ text: decode(at, start), style: null, link: null });
    if (end > start) pieces.push({ text: decode(start, end), style, link: hasLink ? link : null });
    at = Math.max(at, end);
  }
  if (at < bytes.length) pieces.push({ text: decode(at, bytes.length), style: null, link: null });
  const text = pieces.map((p) => p.text).join("");
  return { kind: "rich_text", base, selectable, copy: hasCopy ? copyText : null, text, pieces };
}

// ---- CSS of runs ----

const MONOSPACE = 'ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace';

/** A CSS font-family list for a family name: "" is the system font. A name is quoted, with a generic fallback. */
export function familyCss(name) {
  if (name === "") return "system-ui, sans-serif";
  return `"${name.replace(/["\\]/g, "\\$&")}", sans-serif`;
}

/** The CSS properties of a base style, as an object of camelCase names. */
function baseCss(b) {
  return {
    fontFamily: familyCss(b.family),
    fontSize: `${b.size}px`,
    fontWeight: String(b.weight),
    fontStyle: b.italic ? "italic" : "normal",
    lineHeight: String(b.lineHeight),
    letterSpacing: b.letterSpacing === 0 ? "normal" : `${b.letterSpacing}px`,
    textAlign: b.align,
    color: b.color,
  };
}

/** The CSS properties of a run, only for what the run changes. */
function runCss(s) {
  const css = {};
  if (s.monospace) css.fontFamily = MONOSPACE;
  else if (s.family !== "") css.fontFamily = familyCss(s.family);
  if (s.weight !== null) css.fontWeight = String(s.weight);
  if (s.italic) css.fontStyle = "italic";
  if (s.size !== null) css.fontSize = `${s.size}px`;
  if (s.color !== null) css.color = s.color;
  if (s.background !== null) css.backgroundColor = s.background;
  const lines = [s.underline ? "underline" : "", s.strike ? "line-through" : ""].filter(Boolean).join(" ");
  if (lines !== "") css.textDecorationLine = lines;
  return css;
}

/** The key of a piece's look, to tell whether its node can show a changed piece. */
const pieceKey = (p) => (p.style === null && p.link === null ? "" : `${JSON.stringify(p.style)}|${p.link}`);

/** FNV-1a over UTF-16 code units, twice with different seeds: 53 bits are enough as a cache key. */
export function hash53(string) {
  let a = 0x811c9dc5;
  let b = 0x01000193 ^ 0x5bd1e995;
  for (let i = 0; i < string.length; i++) {
    const c = string.charCodeAt(i);
    a = Math.imul(a ^ c, 0x01000193);
    b = Math.imul(b ^ c, 0x85ebca6b) ^ (b >>> 15);
  }
  return (b >>> 0).toString(36) + (a >>> 0).toString(36);
}

// ---- element ----

/** Sets the props of a spec on a paragraph element, except its pieces. */
function applyBase(el, spec) {
  el.className = `fabrum-control fabrum-rich${spec.selectable ? " selectable" : ""}`;
  Object.assign(el.style, baseCss(spec.base));
  // `none` never wraps; characters can break anywhere; words break at spaces, and a long word breaks too
  el.style.whiteSpace = spec.base.wrap === "none" ? "pre" : "pre-wrap";
  el.style.overflowWrap = spec.base.wrap === "none" ? "normal" : "anywhere";
  el.style.wordBreak = spec.base.wrap === "characters" ? "break-all" : "normal";
}

/**
 * Makes the nodes of `el` show `pieces`. A node is kept when its look is the
 * same, and only its text changes, so a selection inside a paragraph that
 * grows (a streamed message) is not lost. `nodes` is the list that the last
 * call returned.
 */
function applyPieces(doc, el, nodes, pieces, onLink) {
  const next = [];
  pieces.forEach((piece, i) => {
    const key = pieceKey(piece);
    const old = nodes[i];
    if (old && old.key === key) {
      if (old.text !== piece.text) {
        editText(old.node.firstChild, old.text, piece.text);
        old.text = piece.text;
      }
      next.push(old);
      return;
    }
    const made = makePiece(doc, piece, key, onLink);
    if (old) {
      el.replaceChild ? el.replaceChild(made.node, old.node) : (el.insertBefore(made.node, old.node), old.node.remove());
    } else {
      el.appendChild(made.node);
    }
    next.push(made);
  });
  for (let i = pieces.length; i < nodes.length; i++) nodes[i].node.remove();
  return next;
}

/**
 * Changes a text node from `from` to `to` by replacing only the part after
 * their common start. Setting `data` would move every range boundary in the
 * node to its start, and a selection in a message that grows would collapse.
 */
export function editText(node, from, to) {
  let at = 0;
  const limit = Math.min(from.length, to.length);
  while (at < limit && from.charCodeAt(at) === to.charCodeAt(at)) at++;
  // do not cut a surrogate pair
  if (at > 0 && at < limit + 1 && (from.charCodeAt(at - 1) & 0xfc00) === 0xd800) at--;
  node.replaceData(at, from.length - at, to.slice(at));
}

function makePiece(doc, piece, key, onLink) {
  const node = doc.createElement(piece.link !== null ? "a" : "span");
  node.appendChild(doc.createTextNode(piece.text));
  if (piece.style) Object.assign(node.style, runCss(piece.style));
  if (piece.link !== null) {
    node.setAttribute("role", "link");
    node.setAttribute("tabindex", "0");
    node.className = "fabrum-link";
    const id = piece.link;
    node.addEventListener("click", (event) => {
      event.preventDefault();
      onLink(id);
    });
    node.addEventListener("keydown", (event) => {
      if (event.key !== "Enter") return;
      event.preventDefault();
      onLink(id);
    });
  }
  return { node, key, text: piece.text };
}

/**
 * The element kind of `rich_text` for `controls.js` (see `BUILDERS` there):
 * `ctl` is the `Controls`, `rec` the record of the control.
 */
export function richTextBuilder(ctl, rec, EVENTS) {
  const doc = ctl.doc;
  const el = doc.createElement("div");
  el.setAttribute("data-fabrum-text", "");
  let nodes = [];
  let content = null;
  return {
    el,
    input: null,
    focusable: false,
    apply(spec) {
      applyBase(el, spec);
      const key = JSON.stringify([spec.base, spec.pieces]);
      if (key !== content) {
        content = key;
        nodes = applyPieces(doc, el, nodes, spec.pieces, (id) => ctl.emit(rec, EVENTS.link, id));
        rec.sizeKey = hash53(key);
      }
    },
    set() {},
    measure(maxWidth, maxHeight) {
      return measureRich(ctl, rec.sizeKey, rec.spec, maxWidth, maxHeight);
    },
  };
}

// ---- measure ----

/**
 * The size of a paragraph at a width limit (negative: none). The browser
 * measures a probe with the same CSS, and the answer is cached for the
 * content, the limit and the theme, so the page asks the browser only when
 * one of them is new. The cache is dropped when it is large.
 */
function measureRich(ctl, sizeKey, spec, maxWidth, maxHeight) {
  const key = `${sizeKey}|${maxWidth}|${maxHeight}|${ctl.themeGeneration}`;
  let size = ctl.textSizes.get(key);
  if (size) return size;
  let probe = ctl.richProbe;
  if (!probe) {
    const stub = { handle: 0, idLo: 0, idHi: 0 };
    probe = richTextBuilder({ doc: ctl.doc, emit() {} }, stub, { link: 9 });
    // the probe is not text of the page: not for a copy, nor a selection
    probe.el.removeAttribute("data-fabrum-text");
    ctl.richProbe = probe;
    ctl.probeRoot.appendChild(probe.el);
  }
  // the probe's own pieces follow the content: only the look and the limit differ
  probe.apply({ ...spec, selectable: false });
  probe.el.style.maxWidth = maxWidth >= 0 ? `${maxWidth}px` : "";
  probe.el.style.maxHeight = maxHeight >= 0 ? `${maxHeight}px` : "";
  const rect = probe.el.getBoundingClientRect();
  // whole sixty-fourths: a size that rounds down would wrap the text again
  const up = (v) => Math.ceil(v * 64 - 1e-6) / 64;
  size = [up(rect.width), up(rect.height)];
  if (ctl.textSizes.size >= 4096) ctl.textSizes.clear();
  ctl.textSizes.set(key, size);
  return size;
}

// ---- copy ----

/**
 * The text of a copy: the selected part of each paragraph that the selection
 * touches, in document order, with a newline between paragraphs. `paragraphs`
 * are `{ el, copy }`. `clip(el)` gives `{ text, whole }` for the part of
 * the paragraph in the selection (null if it has none). A paragraph that is
 * selected whole gives its `copy` text if it has one, as a drawn selection
 * does on other platforms.
 */
export function copyTextOf(paragraphs, clip) {
  const parts = [];
  for (const { el, copy } of paragraphs) {
    const part = clip(el);
    if (!part) continue;
    parts.push(part.whole && copy !== null ? copy : part.text);
  }
  return parts.length === 0 ? null : parts.join("\n");
}

/** The paragraphs of a host in document order. */
export function paragraphsOf(controls) {
  const out = [];
  const walk = (node) => {
    for (const child of node.children) {
      if (child === controls.probeRoot) continue;
      const rec = controls.byElement.get(child);
      if (rec && (rec.kind === "rich_text" || (rec.kind === "label" && rec.spec.selectable))) {
        out.push({ el: child, copy: rec.kind === "rich_text" ? rec.spec.copy : null });
      } else {
        walk(child);
      }
    }
  };
  walk(controls.host);
  return out;
}

/** The part of a paragraph in a DOM `Range`. */
function clipRange(doc, range) {
  return (el) => {
    if (!range.intersectsNode(el)) return null;
    const part = doc.createRange();
    part.selectNodeContents(el);
    if (range.compareBoundaryPoints(Range.START_TO_START, part) > 0) part.setStart(range.startContainer, range.startOffset);
    if (range.compareBoundaryPoints(Range.END_TO_END, part) < 0) part.setEnd(range.endContainer, range.endOffset);
    const text = part.toString();
    if (text === "") return null;
    return { text, whole: text === el.textContent };
  };
}

/**
 * Handles `copy` for a selection that touches fabrum's paragraphs: the text
 * is built as `copyTextOf` says and set as plain text. Another selection
 * (a text field's, or none) is left to the browser. Returns a function that
 * takes the handler off.
 */
export function installCopy(controls) {
  const doc = controls.doc;
  if (!doc.addEventListener) return () => {};
  const handler = (event) => {
    const selection = doc.getSelection?.();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed || !event.clipboardData) return;
    const range = selection.getRangeAt(0);
    if (!controls.host.contains(range.commonAncestorContainer)) return;
    // the selection of a text field belongs to the field
    const owner = controls.owner(range.commonAncestorContainer);
    if (owner && owner.kind !== "rich_text" && owner.kind !== "label") return;
    const text = copyTextOf(paragraphsOf(controls), clipRange(doc, range));
    if (text === null) return;
    event.clipboardData.setData("text/plain", text);
    event.preventDefault();
  };
  doc.addEventListener("copy", handler);
  return () => doc.removeEventListener("copy", handler);
}
