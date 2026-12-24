"use strict";

// Regression harness for the tool-group header label.
//
// The header is built from an innerHTML template while the stream renders, long
// after boot's I18n.applyAll() ran. A bare data-i18n attribute is therefore
// never translated and the user keeps seeing "tool(s) used" in zh. The label
// must be translated at build time.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const sourcePath = name => path.resolve(__dirname, "../../lib/clacky/web", name);

const autoStub = (extra = {}) => new Proxy(extra, {
  get: (target, key) => (key in target ? target[key] : () => {}),
});

class Element {
  constructor(tag = "div") {
    this.tagName = tag;
    this.style = { setProperty() {} };
    this.dataset = {};
    this.attrs = {};
    this.children = [];
    this.handlers = {};
    this.classes = new Set();
    this._className = "";
    this._innerHTML = "";
    this.textContent = "";
    this.classList = {
      add: n => this.classes.add(n),
      remove: n => this.classes.delete(n),
      toggle: (n, on) => {
        if (on === undefined) {
          if (this.classes.has(n)) { this.classes.delete(n); return false; }
          this.classes.add(n); return true;
        }
        return on ? (this.classes.add(n), true) : (this.classes.delete(n), false);
      },
      contains: n => this.classes.has(n),
    };
  }
  set className(v) { this._className = v; this.classes = new Set(v.split(/\s+/).filter(Boolean)); }
  get className() { return this._className; }
  set innerHTML(v) { this._innerHTML = v; if (v === "") this.children = []; }
  get innerHTML() { return this._innerHTML; }
  setAttribute(k, v) { this.attrs[k] = v; }
  removeAttribute(k) { delete this.attrs[k]; }
  addEventListener(k, fn) { this.handlers[k] = fn; }
  removeEventListener() {}
  appendChild(child) {
    if (child.tagName === "fragment") {
      child.children.forEach(k => this.appendChild(k));
      child.children = [];
      return child;
    }
    this.children.push(child);
    child.parentNode = this;
    return child;
  }
  append(...kids) { kids.forEach(k => this.appendChild(k)); }
  prepend(child) { this.children.unshift(child); return child; }
  remove() {}
  replaceChildren(...kids) { this.children = kids; }
  insertBefore(child) { this.children.unshift(child); return child; }
  querySelector(sel) {
    const found = this._find(sel);
    if (found) return found;
    if (!this._stubs) this._stubs = {};
    if (!this._stubs[sel]) {
      const stub = new Element();
      stub.className = sel.split(",")[0].trim().split(/\s+/).pop().replace(/^\./, "");
      this._stubs[sel] = stub;
    }
    return this._stubs[sel];
  }
  querySelectorAll(sel) { return this._findAll(sel); }
  _matches(sel) {
    return sel.split(",").some(part => part.trim().split(/\s+/).every(token =>
      token.split(".").filter(Boolean).every(cls => this.classes.has(cls))));
  }
  _descendants() {
    return this.children.concat(Object.values(this._stubs || {}));
  }
  _find(sel) {
    for (const child of this._descendants()) {
      if (child._matches && child._matches(sel)) return child;
      const deep = child._find && child._find(sel);
      if (deep) return deep;
    }
    return null;
  }
  _findAll(sel) {
    const out = [];
    for (const child of this.children) {
      if (child._matches && child._matches(sel)) out.push(child);
      if (child._findAll) out.push(...child._findAll(sel));
    }
    return out;
  }
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
  contains() { return false; }
  closest(sel) {
    let node = this;
    while (node) {
      if (node._matches && node._matches(sel)) return node;
      node = node.parentNode;
    }
    return null;
  }
  focus() {}
}

function boot() {
  const nodes = {};
  const unrefTimeout = (fn, ms, ...args) => {
    const timer = setTimeout(fn, ms, ...args);
    if (timer.unref) timer.unref();
    return timer;
  };
  const document = {
    createElement: tag => new Element(tag),
    createDocumentFragment: () => new Element("fragment"),
    getElementById: id => nodes[id] || (nodes[id] = new Element()),
    addEventListener() {},
    dispatchEvent() {},
    querySelector: () => null,
    querySelectorAll: () => [],
    body: new Element(),
  };

  const context = {
    console, Date, Map, Set, Math, JSON, Promise, URL, URLSearchParams,
    setTimeout: unrefTimeout,
    clearTimeout,
    document,
    fetch: async () => ({
      ok: true,
      status: 200,
      json: async () => ({ events: [], has_more: false, has_after: false }),
    }),
    AbortController: class { constructor() { this.signal = {}; } abort() {} },
    WS: { onEvent() {}, setSubscribedSession() {}, send() {} },
    Clacky: {},
    $: id => document.getElementById(id),
    escapeHtml: s => String(s === undefined || s === null ? "" : s)
      .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;"),
    localStorage: { getItem: () => "zh", setItem() {}, removeItem() {} },
    navigator: { language: "zh-CN" },
    Router: autoStub(),
    Projects: autoStub(),
    Tasks: autoStub(),
    Skills: autoStub(),
    Composer: autoStub({ text: () => "", chips: () => [] }),
    IME: autoStub({ track: () => ({ isComposing: () => false, dispose() {} }) }),
    alert() {},
  };
  context.window = context;
  context.globalThis = context;
  vm.createContext(context);

  const messages = document.getElementById("messages");
  context.RenderTarget = { current: () => messages, outer: () => messages };

  vm.runInContext(fs.readFileSync(sourcePath("i18n.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("utils.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("sessions.js"), "utf8"), context);

  const Sessions = vm.runInContext("Clacky.Sessions", context);
  return { Sessions, messages, context };
}

function tests() {
  const { Sessions, messages, context } = boot();
  assert.equal(vm.runInContext("I18n.lang()", context), "zh");

  Sessions.appendToolCall("read", { path: "a" }, null);
  Sessions.appendToolCall("read", { path: "b" }, null);

  const group = messages.children.find(c => c.classes.has("tool-group"));
  assert.ok(group, "a tool group is rendered");

  const header = group.querySelector(".tool-group-header");
  assert.match(header.innerHTML, /个工具调用/, "zh label is translated when the group is built");
  assert.ok(!header.innerHTML.includes("tool(s) used"), "English label never leaks into zh");
}

tests();
console.log("tool_group_label_i18n_test: ok");
