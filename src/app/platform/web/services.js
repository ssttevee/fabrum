// services.js: the services of fabrum's web platform, on the page side.
//
// An ES module without dependencies, imported by fabrum.js. It answers the
// module's service requests (see src/app/platform/web/services.zig):
// dialogs and text entry in `<dialog>`, popup menus in a DOM popover, a file
// chooser in `<input type=file>`, the clipboard, the close guard
// (`beforeunload`) and the page URL with its history.
//
// A request has a kind, a number and a JSON text. The answer is a call into
// the module (`fabrum_reply_*`) with the same number. A page without this
// module (a test in Node) answers every request with "unsupported".

/** The kinds of request: the numbers of `Kind` in services.zig. */
export const KIND = {
  message: 1,
  confirm: 2,
  menu: 3,
  editText: 4,
  openFile: 5,
  openFileData: 6,
  clipboardRead: 7,
  clipboardWrite: 8,
  close: 9,
  cancelClose: 10,
};

import { EVENTS } from "./controls.js";

const STYLE_ID = "fabrum-services-style";
const STYLE = `
dialog.fabrum-dialog { max-width: min(28rem, calc(100vw - 2rem)); padding: 1rem 1.25rem; border-radius: 10px; font: 14px system-ui, sans-serif; }
dialog.fabrum-dialog h2 { margin: 0 0 .5rem; font-size: 1.1em; }
dialog.fabrum-dialog p { margin: 0 0 1rem; white-space: pre-wrap; overflow-wrap: anywhere; }
dialog.fabrum-dialog label { display: block; margin-bottom: .5rem; }
dialog.fabrum-dialog input, dialog.fabrum-dialog textarea { display: block; box-sizing: border-box; width: 100%; margin-top: .25rem; font: inherit; }
dialog.fabrum-dialog .fabrum-buttons { display: flex; flex-wrap: wrap; gap: .5rem; justify-content: flex-end; }
dialog.fabrum-dialog button { font: inherit; padding: .3rem .9rem; }
.fabrum-menu { position: fixed; inset: auto; margin: 0; padding: 4px; min-width: 9rem; max-width: 22rem; border: 1px solid GrayText; border-radius: 8px; background: Canvas; color: CanvasText; font: 14px system-ui, sans-serif; box-shadow: 0 6px 24px rgba(0,0,0,.25); z-index: 2147483647; overflow: auto; }
.fabrum-menu button { display: block; width: 100%; text-align: left; padding: 4px 10px; border: 0; border-radius: 5px; background: none; color: inherit; font: inherit; cursor: default; }
.fabrum-menu button:focus-visible, .fabrum-menu button:hover:not([aria-disabled=true]) { background: Highlight; color: HighlightText; outline: none; }
.fabrum-menu button[aria-disabled=true] { color: GrayText; }
.fabrum-menu .fabrum-header { padding: 4px 10px; font-size: .85em; color: GrayText; }
.fabrum-menu hr { border: 0; border-top: 1px solid GrayText; opacity: .4; margin: 4px 0; }
`;

/**
 * The services of a page.
 *
 * `options`:
 *   host      the host element (menus open at a point of it; focus returns to it)
 *   base      the URL that the app's relative URLs resolve against (a string or URL)
 *   window    the window; `document` is its document
 */
export class Services {
  constructor(options) {
    this.host = options.host;
    this.win = options.window ?? window;
    this.doc = this.win.document;
    const base = new URL(options.base ?? "./", this.doc.baseURI);
    if (!base.pathname.endsWith("/")) base.pathname += "/";
    base.search = "";
    base.hash = "";
    this.baseUrl = base;
    this.fabrum = null;
    this.dialog = null;
    this.menu = null;
    this.lastCopied = null;
    this.closeApproved = false;
    /** True while focus returns to the host, so the host does not take it for Tab. */
    this.restoringFocus = false;
    this.encoder = new TextEncoder();
  }

  /** Connects the services to the running app, and listens for the page's events. */
  attach(fabrum) {
    this.fabrum = fabrum;
    this.onPopState = () => this.callWithText("fabrum_popstate", this.location());
    this.win.addEventListener("popstate", this.onPopState);
    this.onBeforeUnload = (event) => {
      if (this.closeApproved || typeof fabrum.exports?.fabrum_should_close !== "function") return;
      const ok = fabrum.enter((e) => e.fabrum_should_close()) !== 0;
      if (!ok) {
        // the browser may show its own generic question; the app's guard has its own message
        event.preventDefault();
        event.returnValue = "";
      }
    };
    this.win.addEventListener("beforeunload", this.onBeforeUnload);
  }

  /** Takes the page listeners off, and closes what is open. Answers to open requests are lost. */
  dispose() {
    this.closeDialog(null);
    this.closeMenu(null);
    if (this.onPopState) this.win.removeEventListener("popstate", this.onPopState);
    if (this.onBeforeUnload) this.win.removeEventListener("beforeunload", this.onBeforeUnload);
    this.fabrum = null;
  }

  // ---- the requests ----

  /**
   * Starts a request. Returns 1 if the page can do it, else 0.
   *
   * The call comes from inside the module. Showing a dialog or moving focus
   * fires events (`blur` of the host) that call into the module again, which
   * it must not get in the middle of a call. So the request runs in a
   * microtask: after the module's call returns, and still in the same task
   * as the user's click or key, so the browser still allows a file chooser
   * or a clipboard write.
   */
  request(kind, id, payload) {
    if (!Object.values(KIND).includes(kind)) return 0;
    queueMicrotask(() => {
      if (this.dispatch(kind, id, payload)) return;
      // the page could not do it: the app gets the answer of a cancel, so it does not wait for ever
      console.error(`fabrum: service request ${kind} failed`);
      if (id === 0) return;
      if (kind === KIND.confirm || kind === KIND.menu) this.replyIndex(id, null);
      else this.replyFile(id, null, null);
    });
    return 1;
  }

  dispatch(kind, id, payload) {
    try {
      switch (kind) {
        case KIND.message:
          this.showMessage(JSON.parse(payload));
          return 1;
        case KIND.confirm:
          this.showConfirm(id, JSON.parse(payload));
          return 1;
        case KIND.menu:
          this.showMenu(id, JSON.parse(payload));
          return 1;
        case KIND.editText:
          this.showEditText(id, JSON.parse(payload));
          return 1;
        case KIND.openFile:
          this.chooseFile(id, JSON.parse(payload), false);
          return 1;
        case KIND.openFileData:
          this.chooseFile(id, JSON.parse(payload), true);
          return 1;
        case KIND.clipboardWrite:
          this.writeClipboard(payload);
          return 1;
        case KIND.clipboardRead:
          this.readClipboard(id);
          return 1;
        case KIND.close:
          // a page closes only a window that a script opened; the guard must not ask again
          this.closeApproved = true;
          try {
            this.win.close();
          } catch {
            // the browser refuses: the page stays
          }
          // a window that the user opened does not close: the guard works again after a moment
          setTimeout(() => (this.closeApproved = false), 500);
          return 1;
        case KIND.cancelClose:
          this.closeApproved = false;
          return 1;
        default:
          return 0;
      }
    } catch (error) {
      console.error("fabrum: a service request failed:", error);
      return 0;
    }
  }

  // ---- answers: calls into the module ----

  callWithText(name, text) {
    const fabrum = this.fabrum;
    if (!fabrum?.exports?.[name]) return;
    const bytes = this.encoder.encode(text);
    const ptr = fabrum.exports.fabrum_alloc(Math.max(bytes.length, 1));
    if (!ptr) return;
    new Uint8Array(fabrum.memory.buffer, ptr, bytes.length).set(bytes);
    try {
      fabrum.enter((e) => e[name](ptr, bytes.length));
    } finally {
      fabrum.exports.fabrum_free(ptr, Math.max(bytes.length, 1));
    }
  }

  // An answer can start while the module is still in the call that asked (a new
  // dialog ends the old one). The answers wait for a microtask, so the module is
  // never entered twice.

  replyIndex(id, index) {
    queueMicrotask(() => this.fabrum?.enter((e) => e.fabrum_reply_index(id, index ?? -1)));
  }

  replyText(id, text) {
    queueMicrotask(() => {
      if (text === null || text === undefined) {
        this.fabrum?.enter((e) => e.fabrum_reply_text(id, 0, 0, 0));
        return;
      }
      this.withBytes(this.encoder.encode(text), (ptr, len) => this.fabrum.enter((e) => e.fabrum_reply_text(id, ptr, len, 1)));
    });
  }

  /** Answers with a file: its name and bytes (a `File`), or none. */
  replyFile(id, file, bytes) {
    queueMicrotask(() => {
      if (!file) {
        this.fabrum?.enter((e) => e.fabrum_reply_file(id, 0, 0, 0, 0, 0));
        return;
      }
      this.withBytes(this.encoder.encode(file.name), (namePtr, nameLen) =>
        this.withBytes(bytes, (bytesPtr, bytesLen) =>
          this.fabrum.enter((e) => e.fabrum_reply_file(id, namePtr, nameLen, bytesPtr, bytesLen, 1)),
        ),
      );
    });
  }

  /** Copies bytes into the module's memory for the length of `use`. */
  withBytes(bytes, use) {
    const exports = this.fabrum.exports;
    const size = Math.max(bytes.length, 1);
    const ptr = exports.fabrum_alloc(size);
    if (!ptr) return;
    // the memory may have grown in the call: take the view after it
    new Uint8Array(this.fabrum.memory.buffer, ptr, bytes.length).set(bytes);
    try {
      use(ptr, bytes.length);
    } finally {
      exports.fabrum_free(ptr, size);
    }
  }

  // ---- focus ----

  /** Gives focus back to what had it, without the host taking it for a Tab. */
  restoreFocus(target) {
    this.restoringFocus = true;
    try {
      if (target && target.isConnected) target.focus({ preventScroll: true });
    } finally {
      // the focus event is synchronous; the flag stays for the rest of the task
      setTimeout(() => (this.restoringFocus = false), 0);
    }
  }

  ensureStyle() {
    if (this.doc.getElementById(STYLE_ID)) return;
    const style = this.doc.createElement("style");
    style.id = STYLE_ID;
    style.textContent = STYLE;
    this.doc.head.append(style);
  }

  // ---- dialogs ----

  /**
   * Shows a modal `<dialog>`. `build(dialog, done)` fills it; `done(value)` ends it
   * once. Escape ends it with `null`. A dialog that is already open ends with `null`.
   */
  openDialog(label, build, onDone, role = "alertdialog", owner = null) {
    this.ensureStyle();
    this.closeMenu(null);
    this.closeDialog(null);
    const previous = this.doc.activeElement;
    const dialog = this.doc.createElement("dialog");
    dialog.className = "fabrum-dialog";
    dialog.setAttribute("role", role);
    if (label) dialog.setAttribute("aria-label", label);
    let finished = false;
    let escaped = false;
    const done = (value, silent = false) => {
      if (finished) return;
      finished = true;
      if (this.dialog?.element === dialog) this.dialog = null;
      this.restoringFocus = true;
      try {
        if (dialog.open) dialog.close();
        dialog.remove();
      } finally {
        this.restoreFocus(previous);
      }
      if (!silent) onDone(value, escaped);
    };
    dialog.addEventListener("cancel", (event) => {
      event.preventDefault();
      escaped = true;
      done(null);
    });
    build(dialog, done);
    this.doc.body.append(dialog);
    this.dialog = { element: dialog, done, owner };
    dialog.showModal();
    return dialog;
  }

  closeDialog(value) {
    this.dialog?.done(value);
  }

  // ---- declared alerts (`app.dialogs.alert`) ----

  /**
   * Shows the alert that a view declared (a record of `controls.js`). A button
   * answers it with a `response` event. Escape answers with a button named
   * "Cancel", if there is one; otherwise the alert stays until a button is used.
   */
  showAlert(controls, rec, { title, message, buttons }) {
    // not inside the call of the module that made it: see `request`
    queueMicrotask(() => {
      if (!controls.records.has(rec.handle)) return;
      const dialog = this.openDialog(
        title,
        (d, done) => {
          this.heading(d, title, message);
          this.buttons(d, buttons, 0, (index) => done(index));
        },
        (index, escaped) => {
          if (index === null) {
            // another dialog took its place: the alert is still declared, and the app shows it again later
            if (!escaped) return;
            const cancel = buttons.findIndex((b) => b.toLowerCase() === "cancel");
            if (cancel < 0) return this.showAlert(controls, rec, { title, message, buttons });
            index = cancel;
          }
          if (controls.records.has(rec.handle)) controls.emit(rec, EVENTS.response, index);
        },
        "alertdialog",
        rec,
      );
      dialog.querySelectorAll("button")[0]?.focus();
    });
  }

  /** The view no longer declares the alert: it goes away without an answer. */
  dismissAlert(rec) {
    if (this.dialog?.owner === rec) this.dialog.done(null, true);
  }

  heading(dialog, title, text) {
    if (title) {
      const h = this.doc.createElement("h2");
      h.textContent = title;
      dialog.append(h);
    }
    if (text) {
      const p = this.doc.createElement("p");
      p.textContent = text;
      dialog.append(p);
    }
  }

  buttons(dialog, labels, defaultIndex, choose) {
    const row = this.doc.createElement("div");
    row.className = "fabrum-buttons";
    let first = null;
    labels.forEach((label, index) => {
      const button = this.doc.createElement("button");
      button.type = "button";
      button.textContent = label;
      button.addEventListener("click", () => choose(index));
      row.append(button);
      if (index === defaultIndex) button.autofocus = true;
      first ??= button;
    });
    dialog.append(row);
    return row;
  }

  showMessage({ title, text, timeout_ms: timeout }) {
    const dialog = this.openDialog(title || "", (d, done) => {
      this.heading(d, title, text);
      this.buttons(d, ["OK"], 0, () => done(null));
      if (timeout > 0) setTimeout(() => done(null), timeout);
    }, () => {});
    dialog.querySelector("button")?.focus();
  }

  showConfirm(id, { title, text, buttons, default: defaultIndex }) {
    const dialog = this.openDialog(title || "", (d, done) => {
      this.heading(d, title, text);
      this.buttons(d, buttons, defaultIndex, (index) => done(index));
    }, (value) => this.replyIndex(id, value));
    // the default button has focus, so that Enter presses it
    dialog.querySelectorAll("button")[defaultIndex]?.focus();
  }

  showEditText(id, request) {
    const { title, initial, max_len: maxLen, url, numeric, password, email, multiline } = request;
    const dialog = this.openDialog(title || "", (d, done) => {
      const form = this.doc.createElement("form");
      form.method = "dialog";
      const label = this.doc.createElement("label");
      label.textContent = title || "";
      const field = this.doc.createElement(multiline ? "textarea" : "input");
      if (!multiline) field.type = password ? "password" : email ? "email" : url ? "url" : "text";
      if (numeric) field.inputMode = "decimal";
      if (multiline) field.rows = 5;
      field.value = initial ?? "";
      if (maxLen > 0) field.maxLength = maxLen;
      label.append(field);
      form.append(label);
      const submit = () => {
        let value = field.value;
        // the limit is in bytes; `maxlength` counts UTF-16 units
        while (maxLen > 0 && this.encoder.encode(value).length > maxLen) value = [...value].slice(0, -1).join("");
        done(value);
      };
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        submit();
      });
      field.addEventListener("keydown", (event) => {
        if (multiline && event.key === "Enter" && (event.ctrlKey || event.metaKey)) {
          event.preventDefault();
          submit();
        }
      });
      const row = this.buttons(form, ["Cancel", "OK"], 1, (index) => (index === 1 ? submit() : done(null)));
      row.lastChild.type = "submit";
      d.append(form);
      d.fabrumField = field;
    }, (value) => this.replyText(id, value), "dialog");
    dialog.fabrumField?.focus();
    dialog.fabrumField?.select?.();
  }

  // ---- popup menu ----

  closeMenu(index) {
    this.menu?.done(index);
  }

  showMenu(id, { items, at }) {
    this.ensureStyle();
    this.closeDialog(null);
    this.closeMenu(null);
    const previous = this.doc.activeElement;
    const el = this.doc.createElement("div");
    el.className = "fabrum-menu";
    el.setAttribute("role", "menu");
    if (typeof el.showPopover === "function") el.setAttribute("popover", "manual");
    // the levels of submenus that are open: the items shown, and the one that opened them
    const levels = [{ items, from: -1 }];
    let finished = false;

    const done = (index) => {
      if (finished) return;
      finished = true;
      if (this.menu?.element === el) this.menu = null;
      this.doc.removeEventListener("pointerdown", outside, true);
      this.win.removeEventListener("blur", onBlur);
      this.win.removeEventListener("resize", onBlur);
      try {
        if (el.matches(":popover-open")) el.hidePopover();
      } catch {
        // no popover support
      }
      el.remove();
      this.restoreFocus(previous);
      this.replyIndex(id, index);
    };
    const outside = (event) => {
      if (!el.contains(event.target)) done(null);
    };
    const onBlur = () => done(null);

    const enabledButtons = () => [...el.querySelectorAll('button[role^="menuitem"]:not([aria-disabled="true"])')];
    const render = (focusIndex) => {
      el.replaceChildren();
      const level = levels[levels.length - 1];
      level.items.forEach((item, index) => {
        if (item.kind === "separator") {
          const hr = this.doc.createElement("hr");
          hr.setAttribute("role", "separator");
          el.append(hr);
        } else if (item.kind === "header") {
          const h = this.doc.createElement("div");
          h.className = "fabrum-header";
          h.setAttribute("role", "presentation");
          h.textContent = item.title;
          el.append(h);
        } else {
          const button = this.doc.createElement("button");
          button.type = "button";
          button.setAttribute("role", "menuitem");
          button.textContent = item.kind === "submenu" ? `${item.title} ›` : item.title;
          if (item.kind === "submenu") button.setAttribute("aria-haspopup", "menu");
          if (!item.enabled) button.setAttribute("aria-disabled", "true");
          button.dataset.index = String(index);
          button.addEventListener("click", () => {
            if (!item.enabled) return;
            if (item.kind === "submenu") {
              levels.push({ items: item.submenu, from: index });
              render(0);
            } else {
              done(item.id);
            }
          });
          el.append(button);
        }
      });
      const buttons = enabledButtons();
      (buttons[focusIndex] ?? buttons[0])?.focus({ preventScroll: true });
    };
    const back = () => {
      if (levels.length <= 1) return done(null);
      const from = levels.pop().from;
      render(Math.max(0, enabledButtons().findIndex((b) => Number(b.dataset.index) === from)));
    };

    el.addEventListener("keydown", (event) => {
      const buttons = enabledButtons();
      const at = buttons.indexOf(this.doc.activeElement);
      const move = (to) => {
        event.preventDefault();
        buttons[(to + buttons.length) % buttons.length]?.focus({ preventScroll: true });
      };
      switch (event.key) {
        case "ArrowDown": return move(at + 1);
        case "ArrowUp": return move(at < 0 ? -1 : at - 1);
        case "Home": return move(0);
        case "End": return move(-1);
        case "ArrowRight":
          if (this.doc.activeElement?.getAttribute("aria-haspopup")) {
            event.preventDefault();
            this.doc.activeElement.click();
          }
          return;
        case "ArrowLeft":
          event.preventDefault();
          return back();
        case "Escape":
          event.preventDefault();
          return back();
        case "Tab":
          event.preventDefault();
          return done(null);
      }
    });

    this.menu = { element: el, done };
    this.doc.body.append(el);
    render(0);
    if (typeof el.showPopover === "function") {
      try {
        el.showPopover();
      } catch {
        // not connected or not supported: the fixed position still shows it
      }
    }
    // `at` is in the host's points; keep the menu inside the window
    const rect = this.host.getBoundingClientRect();
    const box = el.getBoundingClientRect();
    const winW = this.win.innerWidth;
    const winH = this.win.innerHeight;
    el.style.maxHeight = `${Math.max(80, winH - 16)}px`;
    el.style.left = `${Math.max(0, Math.min(rect.left + at.x, winW - box.width - 4))}px`;
    el.style.top = `${Math.max(0, Math.min(rect.top + at.y, winH - Math.min(box.height, winH - 16) - 4))}px`;
    (enabledButtons()[0])?.focus({ preventScroll: true });
    this.doc.addEventListener("pointerdown", outside, true);
    this.win.addEventListener("blur", onBlur);
    this.win.addEventListener("resize", onBlur);
  }

  // ---- file chooser ----

  chooseFile(id, { extensions }, withData) {
    const input = this.doc.createElement("input");
    input.type = "file";
    if (extensions?.length) input.accept = extensions.map((e) => `.${e}`).join(",");
    input.style.cssText = "position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;pointer-events:none";
    let finished = false;
    const finish = async (file) => {
      if (finished) return;
      finished = true;
      input.remove();
      if (!file) return this.replyFile(id, null, null);
      try {
        // a name only needs no bytes
        const bytes = withData ? new Uint8Array(await file.arrayBuffer()) : new Uint8Array(0);
        this.replyFile(id, file, bytes);
      } catch (error) {
        console.error("fabrum: the file could not be read:", error);
        this.replyFile(id, null, null);
      }
    };
    input.addEventListener("change", () => finish(input.files?.[0] ?? null));
    // Playwright's Firefox sends `cancel` before `change` for a chosen file, so a
    // cancel waits a moment for a change that follows it
    input.addEventListener("cancel", () => setTimeout(() => finish(input.files?.[0] ?? null), 1000));
    this.doc.body.append(input);
    // the call runs inside the click that asked: the browser allows the chooser
    input.click();
  }

  // ---- clipboard ----

  writeClipboard(text) {
    // the app's own copy: a read that the browser refuses still gets it back
    this.lastCopied = text;
    const fallback = () => {
      const area = this.doc.createElement("textarea");
      area.value = text;
      area.setAttribute("readonly", "");
      area.style.cssText = "position:fixed;left:-9999px;top:0;opacity:0";
      this.doc.body.append(area);
      const keep = this.doc.activeElement;
      area.select();
      try {
        this.doc.execCommand("copy");
      } catch {
        // no clipboard at all
      }
      area.remove();
      this.restoreFocus(keep);
    };
    const clipboard = this.win.navigator.clipboard;
    if (clipboard?.writeText) clipboard.writeText(text).catch(fallback);
    else fallback();
  }

  readClipboard(id) {
    const clipboard = this.win.navigator.clipboard;
    const local = () => this.replyText(id, this.lastCopied);
    if (!clipboard?.readText) return local();
    clipboard.readText().then(
      (text) => this.replyText(id, text === "" ? null : text),
      // not allowed, or no text: the program's own copy
      local,
    );
  }

  // ---- the page URL ----

  /** The page URL relative to the base: `path?query#fragment`. */
  location() {
    const url = new URL(this.win.location.href);
    const base = this.baseUrl;
    if (url.origin !== base.origin || !url.pathname.startsWith(base.pathname)) return "";
    return url.pathname.slice(base.pathname.length) + url.search + url.hash;
  }

  /** `mode` 0 pushes, 1 replaces. Returns 0 if done, 1 if the URL is outside the base. */
  setLocation(mode, relative) {
    let url;
    try {
      url = new URL(relative, this.baseUrl);
    } catch {
      return 1;
    }
    // the base ends with a slash, so the prefix test is a test of path segments
    if (url.origin !== this.baseUrl.origin || !url.pathname.startsWith(this.baseUrl.pathname)) return 1;
    try {
      if (mode === 0) this.win.history.pushState(null, "", url.href);
      else this.win.history.replaceState(null, "", url.href);
    } catch {
      return 1;
    }
    return 0;
  }
}
