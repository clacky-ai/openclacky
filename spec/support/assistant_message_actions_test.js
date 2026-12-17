"use strict";

// Assistant replies expose the same hover footer as user bubbles: the
// timestamp and a copy button below the bubble, driven by created_at.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const sourcePath = name => path.resolve(__dirname, "../../lib/clacky/web", name);
const noop = () => {};

class Element {
  constructor(tag = "div") {
    this.tagName = tag;
    this.style = { setProperty: noop };
    this.dataset = new Proxy({}, { set: (t, k, v) => (t[k] = String(v), true) });
    this.attrs = {};
    this.children = [];
    this.handlers = {};
    this.classes = new Set();
    this._className = "";
    this.textContent = "";
    this.innerHTML = "";
    this.classList = {
      add: n => this.classes.add(n),
      remove: n => this.classes.delete(n),
      toggle: (n, on) => (on ? this.classes.add(n) : this.classes.delete(n)),
      contains: n => this.classes.has(n),
    };
  }
  set className(v) { this._className = v; this.classes = new Set(v.split(/\s+/).filter(Boolean)); }
  get className() { return this._className; }
  setAttribute(k, v) { this.attrs[k] = v; }
  removeAttribute(k) { delete this.attrs[k]; }
  addEventListener(k, fn) { this.handlers[k] = fn; }
  removeEventListener() {}
  appendChild(child) { this.children.push(child); child.parentNode = this; return child; }
  append(...kids) { kids.forEach(k => this.appendChild(k)); }
  prepend(child) { this.children.unshift(child); child.parentNode = this; return child; }
  remove() {
    if (!this.parentNode) return;
    const idx = this.parentNode.children.indexOf(this);
    if (idx >= 0) this.parentNode.children.splice(idx, 1);
    this.parentNode = null;
  }
  replaceChildren(...kids) {
    this.children.forEach(c => { c.parentNode = null; });
    kids.forEach(k => { k.parentNode = this; });
    this.children = kids;
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  querySelectorAll(sel) {
    const out = [];
    const walk = node => {
      if (matches(node, sel)) out.push(node);
      node.children.forEach(walk);
    };
    walk(this);
    return out;
  }
  get lastElementChild() { return this.children[this.children.length - 1] || null; }
  get firstChild() { return this.children[0] || null; }
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
  contains() { return false; }
  closest() { return null; }
  focus() {}
}

function matches(node, sel) {
  if (sel.startsWith(".")) return node.classes.has(sel.slice(1));
  return node.tagName === sel;
}

function boot() {
  const messages = new Element();
  const document = {
    createElement: tag => new Element(tag),
    createDocumentFragment: () => new Element("fragment"),
    createTextNode: text => ({ nodeType: 3, textContent: text }),
    getElementById: id => (id === "messages" ? messages : new Element()),
    addEventListener: noop,
    querySelector: () => null,
    querySelectorAll: () => [],
    body: new Element(),
  };
  const autoStub = (extra = {}) => new Proxy(extra, { get: (t, k) => (k in t ? t[k] : noop) });
  const context = {
    console, Date, Map, Set, Math, JSON, Promise, URLSearchParams, setTimeout, clearTimeout,
    document,
    fetch: async () => ({ ok: false, json: async () => ({}) }),
    marked: { Renderer: function Renderer() {}, parse: s => String(s) },
    I18n: { t: k => k, lang: () => "en" },
    WS: { ready: true, onEvent: fn => { context.__dispatcher = fn; }, setSubscribedSession: noop, send: noop },
    Clacky: {},
    $: id => document.getElementById(id),
    escapeHtml: s => String(s ?? ""),
    localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
    Router: autoStub(), Projects: autoStub(), Tasks: autoStub(), Skills: autoStub(),
    Composer: autoStub(), ChatNavigator: autoStub(),
    SkillAC: { renderUserMessageHtml: s => String(s || "") },
    IME: { track: () => ({ isComposing: () => false, dispose: noop }) },
    alert: noop,
  };
  context.window = context;
  context.globalThis = context;
  vm.createContext(context);
  for (const file of ["utils.js", "sessions.js", "ws-dispatcher.js"]) {
    vm.runInContext(fs.readFileSync(sourcePath(file), "utf8"), context);
  }
  const Sessions = vm.runInContext("Clacky.Sessions", context);
  Sessions._setActiveId("s");
  return { Sessions, messages, dispatch: context.__dispatcher };
}

{
  const ts = new Date(2026, 11, 16, 17, 0).getTime() / 1000;
  const { messages, dispatch } = boot();
  dispatch({ type: "assistant_message", session_id: "s", content: "已发送。", created_at: ts });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  assert.ok(wrap, "assistant turn wrapper rendered");
  const bubble = wrap.querySelector(".msg-assistant");
  assert.ok(bubble, "assistant bubble rendered");
  assert.equal(bubble.dataset.createdAt, String(ts));

  const bar = wrap.querySelector(".msg-assistant-actions");
  assert.ok(bar, "assistant action bar rendered below the bubble");
  const time = bar.querySelector(".msg-time");
  assert.ok(time, "action bar carries the timestamp");
  assert.ok(time.textContent.endsWith("17:00"), `unexpected timestamp: ${time.textContent}`);
  const copy = bar.querySelector(".msg-copy-btn");
  assert.ok(copy, "action bar carries the copy button");
  assert.ok(copy.innerHTML.includes("msg-user-copy-icon"), "copy button reuses the shared copy icon");
  assert.ok(copy.innerHTML.includes("msg-user-copy-icon-check"), "copy button reuses the shared copied check icon");
  assert.equal(bar.children[0], time, "timestamp precedes the copy button");
  assert.equal(bar.children[1], copy);

  dispatch({
    type: "token_usage",
    session_id: "s",
    delta_tokens: 323,
    prompt_tokens: 100,
    completion_tokens: 20,
    total_tokens: 120,
  });
  const usage = wrap.querySelector(".token-usage-line");
  assert.ok(usage, "token usage stays inside the assistant turn, above the action bar");
  assert.equal(wrap.children[0], bubble);
  assert.equal(wrap.children[1], bar);
  assert.equal(wrap.children[2], usage);
}

console.log("assistant_message_actions_test: ok");
