"use strict";

// Regression harness for live history_user_message rendering in ws-dispatcher.js.
//
// Messages arriving from IM channels (Feishu, WeChat, etc.) have no optimistic
// bubble in the browser, so the dispatcher must render them immediately even
// when prior history bubbles already carry created_at timestamps. WebUI sends
// already rendered an optimistic bubble and must only receive the created_at
// stamp without duplicating the bubble.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const sourcePath = name => path.resolve(__dirname, "../../lib/clacky/web", name);

class Element {
  constructor(tag = "div") {
    this.tagName = tag;
    this.style = { setProperty() {} };
    const data = {};
    this.dataset = new Proxy(data, {
      set(target, key, value) {
        target[key] = String(value);
        return true;
      },
    });
    this.attrs = {};
    this.children = [];
    this.handlers = {};
    this.classes = new Set();
    this._className = "";
    this.textContent = "";
    this.innerHTML = "";
    this.hidden = false;
    this.disabled = false;
    this.scrollTop = 0;
    this.scrollHeight = 0;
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
  prepend(child) { this.children.unshift(child); return child; }
  remove() {}
  replaceChildren(...kids) { this.children = kids; }
  replaceWith() {}
  insertBefore(child) { this.children.unshift(child); return child; }
  querySelector(sel) {
    if (sel === ".msg-user") return this.children.find(c => c.classes.has("msg-user")) || null;
    if (sel === ".msg-user-wrap") return this.classes.has("msg-user-wrap") ? this : null;
    return null;
  }
  querySelectorAll(sel) {
    const out = [];
    const walk = node => {
      if (sel === ".msg-user-wrap" && node.classes.has("msg-user-wrap")) out.push(node);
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

function boot() {
  const nodes = {};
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

  const context = {
    console, Date, Map, Set, Math, JSON, Promise, URLSearchParams,
    setTimeout, clearTimeout,
    document,
    fetch: async () => ({ ok: false, json: async () => ({}) }),
    marked: { parse: s => String(s) },
    I18n: { t: key => key, lang: () => "en" },
    WS: {
      ready: true,
      onEvent: fn => { context.__dispatcher = fn; },
      setSubscribedSession() {},
      send() {},
    },
    Clacky: {},
    $: id => document.getElementById(id),
    escapeHtml: s => String(s === undefined || s === null ? "" : s),
    localStorage: { getItem: () => null, setItem() {}, removeItem() {} },
    Router: { navigate() {} },
    Projects: { renderSection() {} },
    Tasks: { load() {} },
    Skills: { load() {} },
    Composer: { setText() {} },
    RenderTarget: { outer: () => document.getElementById("messages") },
    SkillAC: { renderUserMessageHtml: (content) => String(content || "") },
    IME: { track: () => ({ isComposing: () => false, dispose() {} }) },
    ChatNavigator: { refresh() {} },
    alert() {},
  };
  context.window = context;
  context.globalThis = context;
  vm.createContext(context);

  vm.runInContext(fs.readFileSync(sourcePath("utils.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("sessions.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(sourcePath("ws-dispatcher.js"), "utf8"), context);

  const Sessions = vm.runInContext("Clacky.Sessions", context);
  Sessions._setActiveId("s");
  const messages = document.getElementById("messages");
  const userWraps = () => messages.querySelectorAll(".msg-user-wrap");
  return { Sessions, messages, userWraps, dispatch: context.__dispatcher };
}

function tests() {
  // 1. Existing history bubbles have created_at. A live Feishu message must
  //    still append a new bubble instead of stamping the previous history one.
  {
    const { messages, userWraps, dispatch } = boot();
    const oldWrap = new Element("div");
    oldWrap.className = "msg-user-wrap";
    const oldBubble = new Element("div");
    oldBubble.className = "msg msg-user";
    oldBubble.dataset.createdAt = "1000.5";
    oldWrap.appendChild(oldBubble);
    messages.appendChild(oldWrap);

    dispatch({ type: "history_user_message", session_id: "s", content: "来自飞书", created_at: 2000.25 });

    assert.equal(userWraps().length, 2, "channel message appends a second user bubble");
    assert.equal(oldBubble.dataset.createdAt, "1000.5", "previous history bubble timestamp is untouched");
    const newBubble = userWraps()[1].querySelector(".msg-user");
    assert.equal(newBubble.innerHTML, "来自飞书");
    assert.equal(newBubble.dataset.createdAt, "2000.25");
  }

  // 2. WebUI send path renders an optimistic bubble first; the WS broadcast
  //    only stamps created_at and does not duplicate the bubble.
  {
    const { Sessions, userWraps, dispatch } = boot();
    Sessions.appendMsg("user", "来自网页", { time: new Date() });
    Sessions.noteOptimisticUserBubble();
    assert.equal(userWraps().length, 1);

    dispatch({ type: "history_user_message", session_id: "s", content: "来自网页", created_at: 3000.5 });

    assert.equal(userWraps().length, 1, "optimistic bubble is reused");
    assert.equal(userWraps()[0].querySelector(".msg-user").dataset.createdAt, "3000.5");
  }

  // 3. Events for inactive sessions must not touch the active session DOM.
  {
    const { userWraps, dispatch } = boot();
    dispatch({ type: "history_user_message", session_id: "other", content: "后台会话", created_at: 4000 });
    assert.equal(userWraps().length, 0);
  }
}

tests();
console.log("channel_user_message_live_test: ok");
