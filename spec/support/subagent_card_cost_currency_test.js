"use strict";

// Regression harness for C-5944: the replayed subagent card must show its
// cost in the currency selected in Settings, matching the token usage rows
// and the status bar.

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
    this.parentNode = null;
    this.classes = new Set();
    this._className = "";
    this._innerHTML = "";
    this.textContent = "";
    this.classList = {
      add: n => this.classes.add(n),
      remove: n => this.classes.delete(n),
      toggle: (n, on) => (on ? this.classes.add(n) : this.classes.delete(n)),
      contains: n => this.classes.has(n),
    };
  }
  set className(v) { this._className = v; this.classes = new Set(v.split(/\s+/).filter(Boolean)); }
  get className() { return this._className; }
  set innerHTML(v) {
    this._innerHTML = v;
    this.children = [];
    for (const m of String(v).matchAll(/<span class="([^"]+)">([^<]*)<\/span>/g)) {
      const span = new Element("span");
      span.className = m[1];
      span.textContent = m[2];
      this.appendChild(span);
    }
  }
  get innerHTML() { return this._innerHTML; }
  setAttribute(k, v) { this.attrs[k] = v; }
  removeAttribute(k) { delete this.attrs[k]; }
  addEventListener() {}
  removeEventListener() {}
  appendChild(child) { this.children.push(child); child.parentNode = this; return child; }
  append(...kids) { kids.forEach(k => this.appendChild(k)); }
  prepend(child) { this.children.unshift(child); child.parentNode = this; return child; }
  remove() {
    if (!this.parentNode) return;
    this.parentNode.children = this.parentNode.children.filter(c => c !== this);
    this.parentNode = null;
  }
  replaceChildren(...kids) { this.children = []; this.append(...kids); }
  insertBefore(child) { return this.prepend(child); }
  _all(cls, out = []) {
    this.children.forEach(c => {
      if (c.classes && c.classes.has(cls)) out.push(c);
      if (c._all) c._all(cls, out);
    });
    return out;
  }
  querySelector(sel) { return sel.startsWith(".") ? (this._all(sel.slice(1))[0] || null) : null; }
  querySelectorAll(sel) { return sel.startsWith(".") ? this._all(sel.slice(1)) : []; }
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
  contains() { return false; }
  closest() { return null; }
  focus() {}
}

const SID = "s1";

async function boot({ currency, exchangeRate } = {}) {
  const nodes = {};
  const storage = new Map();
  if (currency) storage.set("clacky-currency", currency);
  if (exchangeRate) storage.set("clacky-exchange-rate", String(exchangeRate));

  const document = {
    createElement: tag => new Element(tag),
    createDocumentFragment: () => new Element("fragment"),
    createTextNode: text => ({ nodeType: 3, textContent: text }),
    getElementById: id => nodes[id] || (nodes[id] = new Element()),
    addEventListener() {},
    querySelector: () => null,
    querySelectorAll: () => [],
    body: new Element(),
  };

  const events = [
    { type: "subagent_start", skill: "recall-memory", iterations: 2, cost_usd: 0.0019 },
    { type: "subagent_end" },
  ];

  const context = {
    console, Date, Map, Set, Math, JSON, Promise, URLSearchParams, AbortController,
    setTimeout, clearTimeout,
    document,
    fetch: async () => ({
      ok: true,
      json: async () => ({ events, has_more: false, has_after: false }),
    }),
    I18n: { t: key => key, lang: () => "en" },
    WS: {
      ready: true,
      onEvent: () => {},
      setSubscribedSession() {},
      send() {},
    },
    Clacky: {},
    $: id => document.getElementById(id),
    escapeHtml: s => String(s === undefined || s === null ? "" : s),
    localStorage: {
      getItem: k => (storage.has(k) ? storage.get(k) : null),
      setItem: (k, v) => storage.set(k, String(v)),
      removeItem: k => storage.delete(k),
    },
    Router: autoStub({ current: "session" }),
    Projects: autoStub(),
    Tasks: autoStub(),
    Skills: autoStub(),
    SkillAC: autoStub({ renderUserMessageHtml: s => s }),
    Composer: autoStub({ text: () => "", chips: () => [] }),
    IME: autoStub({ track: () => ({ isComposing: () => false, dispose() {} }) }),
    alert() {},
  };
  context.window = context;
  context.globalThis = context;
  vm.createContext(context);

  vm.runInContext(fs.readFileSync(sourcePath("utils.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("features/billing/store.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("sessions.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("ws-dispatcher.js"), "utf8"), context);

  const Sessions = vm.runInContext("Clacky.Sessions", context);
  Sessions.setAll([{ id: SID, name: SID, status: "idle", source: "manual",
                     created_at: "2026-09-01T00:00:00+08:00", updated_at: "2026-09-01T00:00:00+08:00" }]);
  Sessions._setActiveId(SID);

  assert.equal(await Sessions.loadHistory(SID), true, "history loads");
  const messages = document.getElementById("messages");
  const status = messages.querySelector(".msg-phase-status");
  assert.ok(status, "subagent card is rendered");
  return status.textContent;
}

async function tests() {
  assert.equal(await boot({ currency: "CNY", exchangeRate: 10 }),
    " ✓ 2 iter · ¥0.0190", "CNY setting shows converted yuan");
  assert.equal(await boot({ currency: "USD", exchangeRate: 10 }),
    " ✓ 2 iter · $0.0019", "USD setting keeps the original dollar cost");
}

tests().then(
  () => console.log("subagent_card_cost_currency_test: ok"),
  err => { console.error(err); process.exit(1); }
);
