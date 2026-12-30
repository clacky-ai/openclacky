"use strict";

// Live IM messages must append even when prior history bubbles have created_at;
// WebUI sends only stamp/retract their own queued optimistic bubble.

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
    const siblings = this.parentNode.children;
    const idx = siblings.indexOf(this);
    if (idx >= 0) siblings.splice(idx, 1);
    this.parentNode = null;
  }
  replaceChildren(...kids) {
    this.children.forEach(c => { c.parentNode = null; });
    kids.forEach(k => { k.parentNode = this; });
    this.children = kids;
  }
  replaceWith() {}
  insertBefore(child) { return this.prepend(child); }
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
  get parentElement() { return this.parentNode || null; }
  get nextSibling() {
    const siblings = this.parentNode ? this.parentNode.children : [];
    return siblings[siblings.indexOf(this) + 1] || null;
  }
  get firstChild() { return this.children[0] || null; }
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
  get scrollTop() { return this._scrollTop || 0; }
  set scrollTop(v) { this._scrollTop = v; }
  get scrollHeight() { return this.children.length * 100; }
  get clientHeight() { return 0; }
  contains() { return false; }
  closest() { return null; }
  focus() {}
}

function boot() {
  const sent = [];
  const nodes = {};
  const document = {
    createElement: tag => new Element(tag),
    createDocumentFragment: () => new Element("fragment"),
    createTextNode: text => ({ nodeType: 3, textContent: text }),
    getElementById: id => nodes[id] || (nodes[id] = new Element()),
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
    marked: { parse: String },
    I18n: { t: k => k, lang: () => "en" },
    WS: { ready: true, onEvent: fn => { context.__dispatcher = fn; }, setSubscribedSession: noop, send: msg => sent.push(msg) },
    Modal: { confirmOnce: async () => true },
    requestAnimationFrame: noop,
    Clacky: {},
    $: id => document.getElementById(id),
    escapeHtml: s => String(s ?? ""),
    localStorage: { getItem: () => null, setItem: noop, removeItem: noop },
    Router: autoStub(), Projects: autoStub(), Tasks: autoStub(), Skills: autoStub(),
    Composer: autoStub(), ChatNavigator: autoStub(),
    RenderTarget: { outer: () => document.getElementById("messages") },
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
  const wraps = () => document.getElementById("messages").querySelectorAll(".msg-user-wrap");
  const clearView = () => document.getElementById("messages").replaceChildren();
  const send = text => Sessions.noteOptimisticUserBubble(Sessions.appendMsg("user", text, { time: new Date() }));
  return { Sessions, sent, wraps, send, clearView, dispatch: context.__dispatcher, messages: () => document.getElementById("messages") };
}

{
  // Live channel message appends without overwriting prior history bubbles.
  const { wraps, dispatch } = boot();
  dispatch({ type: "history_user_message", session_id: "s", content: "旧消息", created_at: 1000.5 });
  dispatch({ type: "history_user_message", session_id: "s", content: "来自飞书", created_at: 2000.25 });
  assert.equal(wraps().length, 2);
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "1000.5");
  assert.equal(wraps()[1].querySelector(".msg-user").innerHTML, "来自飞书");
  assert.equal(wraps()[1].querySelector(".msg-user").dataset.createdAt, "2000.25");
}

{
  // Optimistic WebUI bubble is stamped in place; two in-flight sends stamp in FIFO order.
  const { wraps, send, dispatch } = boot();
  send("第一条");
  send("第二条");
  dispatch({ type: "history_user_message", session_id: "s", content: "第一条", created_at: 3100 });
  dispatch({ type: "history_user_message", session_id: "s", content: "第二条", created_at: 3200 });
  assert.equal(wraps().length, 2);
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "3100");
  assert.equal(wraps()[1].querySelector(".msg-user").dataset.createdAt, "3200");
}

{
  // Enqueued send retracts both bubble and queue entry; next IM message still renders.
  const { wraps, send, dispatch } = boot();
  send("排队消息");
  dispatch({ type: "input_enqueued", session_id: "s", id: "q1" });
  assert.equal(wraps().length, 0);
  dispatch({ type: "history_user_message", session_id: "s", content: "飞书新消息", created_at: 3300 });
  dispatch({ type: "history_user_message", session_id: "other", content: "后台会话", created_at: 3400 });
  assert.equal(wraps().length, 1);
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "3300");
}

{
  // Switching sessions clears #messages, detaching the queued wrap. A send
  // made after coming back must still render — the ghost must not swallow it.
  const { wraps, send, dispatch, clearView } = boot();
  send("切走前发的");
  clearView();
  dispatch({ type: "history_user_message", session_id: "s", content: "回来后的新消息", created_at: 4100 });
  assert.equal(wraps().length, 1);
  assert.equal(wraps()[0].querySelector(".msg-user").innerHTML, "回来后的新消息");
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "4100");
}

{
  // Same ghost, but a new optimistic bubble is queued behind it: the stamp
  // must land on the visible bubble, not vanish into the detached one.
  const { wraps, send, dispatch, clearView } = boot();
  send("切走前发的");
  clearView();
  send("回来后的第一条");
  dispatch({ type: "history_user_message", session_id: "s", content: "回来后的第一条", created_at: 4200 });
  assert.equal(wraps().length, 1);
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "4200");
}

{
  // Steering input renders once and enters dedup, so a history replay skips it.
  const { Sessions, wraps, dispatch } = boot();
  const marks = [];
  const realMark = Sessions.markRendered;
  Sessions.markRendered = (id, ts) => { marks.push([id, ts]); realMark(id, ts); };
  dispatch({ type: "history_user_message", session_id: "s", content: "插话", created_at: 5100, steering: true });
  assert.equal(wraps().length, 1);
  assert.equal(wraps()[0].querySelector(".msg-user").dataset.createdAt, "5100");
  assert.deepEqual(marks, [["s", 5100]]);
}

// Drive the real edit button and editor controls of a rendered user bubble.
function findByClass(node, name) {
  if (node.classes?.has(name)) return node;
  for (const child of node.children || []) {
    const hit = findByClass(child, name);
    if (hit) return hit;
  }
  return null;
}

async function openEditor(wrap) {
  await findByClass(wrap, "msg-edit-btn").handlers.click({ stopPropagation: noop });
  return wrap.querySelector(".msg-user");
}

async function resend(wrap, text) {
  const el = await openEditor(wrap);
  findByClass(el, "msg-user-edit-textarea").value = text;
  findByClass(el, "msg-user-edit-send").handlers.click();
}

(async () => {
  {
    // Editing replaces the bubble and all later output; the echo stamps the
    // replacement. A second edit must target the new timestamp.
    const { sent, wraps, dispatch } = boot();
    dispatch({ type: "history_user_message", session_id: "s", content: "更早的", created_at: 1000 });
    dispatch({ type: "history_user_message", session_id: "s", content: "原消息", created_at: 2000 });
    dispatch({ type: "history_user_message", session_id: "s", content: "后续", created_at: 3000 });

    await resend(wraps()[1], "改一次");
    dispatch({ type: "history_user_message", session_id: "s", content: "改一次", created_at: 4000 });
    assert.deepEqual(wraps().map(w => w.querySelector(".msg-user").innerHTML), ["更早的", "改一次"]);
    assert.equal(wraps()[1].querySelector(".msg-user").dataset.createdAt, "4000");

    await resend(wraps()[1], "改两次");
    dispatch({ type: "history_user_message", session_id: "s", content: "改两次", created_at: 5000 });
    assert.deepEqual(wraps().map(w => w.querySelector(".msg-user").innerHTML), ["更早的", "改两次"]);
    assert.equal(wraps()[1].querySelector(".msg-user").dataset.createdAt, "5000");
    assert.deepEqual(sent.filter(m => m.type === "edit_message").map(m => m.created_at), ["2000", "4000"]);
  }

  {
    // Cancelling restores the original bubble and sends nothing.
    const { sent, wraps, dispatch } = boot();
    dispatch({ type: "history_user_message", session_id: "s", content: "原消息", created_at: 2000 });
    const el = await openEditor(wraps()[0]);
    findByClass(el, "msg-user-edit-cancel").handlers.click();
    assert.equal(wraps().length, 1);
    assert.equal(el.innerHTML, "原消息");
    assert.equal(sent.some(m => m.type === "edit_message"), false);
  }

  {
    // Sending a message jumps the stream to the bottom.
    const { send, messages } = boot();
    const stream = messages();
    assert.equal(stream.scrollTop, 0);
    send("新消息");
    assert.equal(stream.scrollTop, stream.scrollHeight);
  }

  console.log("channel_user_message_live_test: ok");
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
