"use strict";

// Behavioural harness for the terminal panel's shell identity across reloads
// (default_extensions/terminal/panels/terminal/view.js). The shell outlives the
// page, so the id it lives under is kept in sessionStorage: a reload re-attaches
// to that shell instead of starting a second one and leaving the first orphaned
// until the server reaps it. The xterm instance, the WS and the HTTP routes are
// all stubbed; only the panel's own state machine is exercised.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class Element {
  constructor(tag = "div") {
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.parentNode = null;
    this.className = "";
    this.textContent = "";
    this.style = {};
    this.clientWidth = 600;
    this.clientHeight = 400;
    this.isConnected = true;
  }
  appendChild(child) {
    this.children.push(child);
    child.parentNode = this;
    return child;
  }
  removeChild(child) {
    this.children = this.children.filter((c) => c !== child);
    child.parentNode = null;
    return child;
  }
  addEventListener() {}
}

class FakeTerminal {
  constructor() {
    this.cols = 80;
    this.rows = 24;
    this.element = null;
    this.written = [];
    this.writeCols = null;
    this.resets = 0;
    this.disposed = false;
  }
  loadAddon() {}
  onData(fn) { this._onData = fn; }
  onResize(fn) { this._onResize = fn; }
  // Mirrors xterm: resize always fires onResize, even when nothing moved.
  resize(cols, rows) {
    this.cols = cols;
    this.rows = rows;
    if (this._onResize) this._onResize({ cols, rows });
  }
  open(host) {
    this.element = new Element("div");
    host.appendChild(this.element);
  }
  write(data, callback) {
    this.written.push(data);
    this.writeCols = this.cols;
    if (typeof callback === "function") callback();
  }
  reset() { this.resets += 1; }
  dispose() { this.disposed = true; }
  focus() {}
}

function boot({ stored = null } = {}) {
  const storage = new Map();
  if (stored) storage.set("clacky.terminal.term.S1", stored);

  const frames = [];
  const eventHandlers = [];
  const openCalls = [];
  const closedTabs = [];
  const mounts = [];
  const elements = {};

  const document = {
    head: new Element("head"),
    documentElement: new Element("html"),
    getElementById: (id) => elements[id] || null,
    createElement: (tag) => {
      const el = new Element(tag);
      if (tag === "script") el.onload = null;
      return el;
    },
  };
  // Script tags resolve synchronously so the asset promise settles inside the
  // test's own await chain rather than on an event loop nobody pumps.
  const originalAppend = document.head.appendChild.bind(document.head);
  document.head.appendChild = (child) => {
    const el = originalAppend(child);
    elements[child.id || ""] = child;
    if (typeof child.onload === "function") child.onload();
    return el;
  };

  const context = {
    console,
    document,
    Promise,
    Uint8Array,
    atob: (s) => Buffer.from(s, "base64").toString("binary"),
    getComputedStyle: () => ({ getPropertyValue: () => "" }),
    requestAnimationFrame: (fn) => { fn(); return 1; },
    cancelAnimationFrame: () => {},
    setTimeout,
    clearTimeout,
    ResizeObserver: class { observe() {} disconnect() {} },
    sessionStorage: {
      getItem: (k) => (storage.has(k) ? storage.get(k) : null),
      setItem: (k, v) => storage.set(k, String(v)),
      removeItem: (k) => storage.delete(k),
    },
    Terminal: FakeTerminal,
    FitAddon: { FitAddon: class { fit() {} } },
    I18n: { t: (key) => key },
    fetch: async (url, options) => {
      openCalls.push({ url, body: JSON.parse(options.body) });
      return { ok: true, status: 200, json: async () => ({ term_id: "new-term" }) };
    },
    Clacky: {
      WS: {
        onEvent: (fn) => eventHandlers.push(fn),
        send: (frame) => frames.push(frame),
      },
      ext: {
        context: { sessionId: "S1" },
        closeTab: (...args) => closedTabs.push(args),
        ui: { mount: (slot, spec, meta) => mounts.push({ slot, spec, meta }) },
      },
    },
  };
  context.window = context;
  context.globalThis = context;

  const source = fs.readFileSync(
    path.resolve(__dirname, "../../lib/clacky/default_extensions/terminal/panels/terminal/view.js"),
    "utf8"
  );
  vm.createContext(context);
  vm.runInContext(source, context);

  return {
    mount: mounts[0],
    frames,
    openCalls,
    closedTabs,
    storage,
    emit: (event) => eventHandlers.forEach((fn) => fn(event)),
  };
}

async function settle() {
  for (let i = 0; i < 8; i += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
}

// A page load: mount the panel, render the tab body, let the asset promise and
// the shell handshake settle.
async function openPanel(state) {
  const rt = state.mount.spec.create({ sessionId: "S1" });
  const container = new Element("div");
  state.mount.spec.render(container, { sessionId: "S1" }, rt);
  await settle();
  return rt;
}

const attachFrames = (frames) => frames.filter((f) => f.type === "ext.terminal.attach");

(async () => {
  // 1. A reload finds the previous shell's id and re-attaches instead of opening
  //    a second shell behind the first one's back.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    assert.equal(rt.termId, "old-term", "the stored id is adopted on create");
    assert.equal(state.openCalls.length, 0, "a remembered shell must not be replaced by a new one");
    const attach = attachFrames(state.frames);
    assert.equal(attach.length, 1, "the panel re-attaches to the remembered shell");
    assert.equal(attach[0].term_id, "old-term");
  }

  // 2. The remembered shell died with a server restart: start a new one in the
  //    tab the user reopened instead of closing that tab under them.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    state.emit({ type: "ext.terminal.gone", term_id: "old-term" });
    await settle();
    assert.equal(state.openCalls.length, 1, "a vanished shell is replaced");
    assert.equal(rt.termId, "new-term");
    assert.equal(state.storage.get("clacky.terminal.term.S1"), "new-term", "the replacement is remembered");
    assert.equal(state.closedTabs.length, 0, "a reload must not close the tab it was asked to reopen");
  }

  // 3. A recalled shell that already exited is replaced the same way.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    state.emit({ type: "ext.terminal.ready", term_id: "old-term", status: "exited", replay: "" });
    await settle();
    assert.equal(state.openCalls.length, 1, "an exited shell is replaced on recall");
    assert.equal(rt.termId, "new-term");
    assert.equal(state.closedTabs.length, 0);
  }

  // 4. A shell that exits while the user is looking at it still closes its tab,
  //    as it did before reloads could be recalled.
  {
    const state = boot({ stored: "old-term" });
    await openPanel(state);
    state.emit({ type: "ext.terminal.ready", term_id: "old-term", status: "running", replay: "" });
    state.emit({ type: "ext.terminal.exit", term_id: "old-term", exit_code: 0 });
    await settle();
    assert.equal(state.closedTabs.length, 1, "exit closes the tab");
    assert.equal(state.openCalls.length, 0, "exit does not start a replacement shell");
  }

  // 5. Restart drops the remembered id before opening a new shell, so the page
  //    that is about to reload does not resurrect the shell it discarded.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    const menu = state.mount.meta.tab.menu(rt);
    assert.equal(Array.from(menu).map((item) => item.id).join(), "restart");
    menu[0].run();
    await settle();
    assert.equal(state.openCalls.length, 1, "restart opens a new shell");
    assert.equal(rt.termId, "new-term");
    assert.equal(state.storage.get("clacky.terminal.term.S1"), "new-term");
    assert.ok(
      state.frames.some((f) => f.type === "ext.terminal.close" && f.term_id === "old-term"),
      "restart closes the shell it replaces"
    );
  }

  // 6. A first visit has nothing remembered and opens a shell as before.
  {
    const state = boot();
    const rt = await openPanel(state);
    assert.equal(state.openCalls.length, 1);
    assert.equal(rt.termId, "new-term");
    assert.equal(state.storage.get("clacky.terminal.term.S1"), "new-term");
  }

  // 7. The grid is the only authority on its own width. A fit that moves cols
  //    (a drag, a scrollbar appearing, a replay that re-wrapped) must reach the
  //    PTY, otherwise the shell keeps drawing prompts for a width the view no
  //    longer has and strands a PROMPT_EOL_MARK on every line.
  {
    const state = boot();
    const rt = await openPanel(state);
    assert.equal(state.frames.filter((f) => f.type === "ext.terminal.resize").length, 0,
      "a freshly opened shell is already at the grid's size");

    rt.term.resize(40, 20);
    const resizes = state.frames.filter((f) => f.type === "ext.terminal.resize");
    assert.equal(resizes.length, 1, "a width change is reported once");
    assert.equal(resizes[0].cols, 40);
    assert.equal(resizes[0].rows, 20);
    assert.equal(resizes[0].term_id, "new-term");
  }

  // 8. Re-asserting the size the PTY already has must not produce a resize
  //    frame: every SIGWINCH makes the shell redraw its prompt into the replay
  //    ring, so a redundant frame turns every reload into more scrollback.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    state.frames.length = 0;
    state.emit({ type: "ext.terminal.ready", term_id: "old-term", status: "running", cols: 32, rows: 10, replay: "AAAA" });
    await settle();
    rt.term.resize(32, 10);
    await settle();
    assert.equal(state.frames.filter((f) => f.type === "ext.terminal.resize").length, 0,
      "the PTY's own size is not echoed back to it");
  }

  // 9. A replay is parsed at the width it was recorded at, then handed back to
  //    the container. Parsing it at any other width re-wraps lines the shell
  //    had already committed to, and its line-erase sequence then clears the
  //    wrong row — the PROMPT_EOL_MARK stays visible.
  {
    const state = boot({ stored: "old-term" });
    const rt = await openPanel(state);
    state.emit({ type: "ext.terminal.ready", term_id: "old-term", status: "running", cols: 32, rows: 10, replay: "AAAA" });
    await settle();
    assert.equal(rt.term.writeCols, 32, "the replay is parsed at the PTY's width, not the container's");
    assert.equal(rt.term.written.some((chunk) => chunk.length === 3), true, "the replay bytes are written");
  }

  console.log("terminal reattach tests passed");
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
