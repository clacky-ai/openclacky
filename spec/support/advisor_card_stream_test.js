"use strict";

// Regression harness for the advisor recommendation card living at the tail
// of the message stream instead of in the composer slot. Loads the real
// extension panel script against a minimal DOM fake; the stream observer is
// driven by hand so the test controls when the stream "mutated".

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const viewPath = path.resolve(
  __dirname,
  "../../lib/clacky/default_extensions/advisor/panels/advisor/view.js"
);

class Element {
  constructor(tag) {
    this.tagName = String(tag || "div").toUpperCase();
    this.children = [];
    this.parentNode = null;
    this.className = "";
    this.textContent = "";
    this.innerHTML = "";
    this.style = {};
    this.dataset = {};
    this.attributes = {};
    this.listeners = {};
    this.scrollHeight = 0;
    this.scrollTop = 0;
    this.clientHeight = 0;
  }

  appendChild(child) {
    if (child.parentNode) child.remove();
    this.children.push(child);
    child.parentNode = this;
    return child;
  }

  remove() {
    const p = this.parentNode;
    if (!p) return;
    const i = p.children.indexOf(this);
    if (i >= 0) p.children.splice(i, 1);
    this.parentNode = null;
  }

  get lastElementChild() {
    return this.children.length ? this.children[this.children.length - 1] : null;
  }

  setAttribute(k, v) { this.attributes[k] = String(v); }
  addEventListener(type, fn) { (this.listeners[type] || (this.listeners[type] = [])).push(fn); }
  click() { (this.listeners.click || []).forEach((fn) => fn({ stopPropagation() {} })); }
}

class TextNode {
  constructor(text) { this.textContent = text; this.parentNode = null; }
  remove() {
    const p = this.parentNode;
    if (!p) return;
    const i = p.children.indexOf(this);
    if (i >= 0) p.children.splice(i, 1);
    this.parentNode = null;
  }
}

function findByClass(root, cls) {
  for (const child of root.children || []) {
    if (typeof child.className === "string" && child.className.split(" ").includes(cls)) return child;
    const hit = findByClass(child, cls);
    if (hit) return hit;
  }
  return null;
}

function boot() {
  const messages = new Element("div");
  const observers = [];
  const subscriptions = {};

  class MutationObserver {
    constructor(cb) { this.cb = cb; this.target = null; observers.push(this); }
    observe(target) { this.target = target; }
    disconnect() { this.target = null; }
  }

  const Clacky = {
    ext: {
      context: { sessionId: "s1" },
      subscribe: (name, fn) => { (subscriptions[name] || (subscriptions[name] = [])).push(fn); },
      ui: { mount: () => {} },
      refreshSlots: () => {},
    },
    Composer: { setText: () => {} },
    Modal: { toast: () => {} },
  };

  const document = {
    head: new Element("head"),
    createElement: (tag) => new Element(tag),
    createTextNode: (text) => new TextNode(text),
    getElementById: (id) => (id === "messages" ? messages : null),
    querySelector: () => null,
    addEventListener: () => {},
  };

  const sandbox = {
    console,
    document,
    window: { Clacky },
    Clacky,
    MutationObserver,
    requestAnimationFrame: (fn) => fn(),
  };

  vm.runInNewContext(fs.readFileSync(viewPath, "utf8"), sandbox, { filename: viewPath });

  const emit = (name, payload) => {
    (subscriptions[name] || []).forEach((fn) => fn(payload));
  };
  const observer = () => observers.find((o) => o.target === messages);
  const fireStreamMutation = () => { const o = observer(); if (o) o.cb([]); };

  return { messages, Clacky, emit, observer, fireStreamMutation };
}

const { messages, Clacky, emit, fireStreamMutation } = boot();

// Loading the script alone must not paint anything or observe the stream.
assert.equal(messages.children.length, 0, "no card before any advisor event");

// ── pending event: card is appended as the last child of #messages ──────
emit("ext.advisor.pending", { sessionId: "s1", run_id: "r1" });
let card = findByClass(messages, "advisor-card");
assert.ok(card, "pending event renders the advisor card");
assert.equal(messages.lastElementChild, card, "card sits at the tail of the stream");
assert.ok(findByClass(card, "advisor-pending"), "pending state shows the spinner row");

// ── a new message appended to the stream pushes the card back to the tail ─
const liveMsg = new Element("div");
liveMsg.className = "msg-assistant-wrap";
messages.appendChild(liveMsg);
assert.notEqual(messages.lastElementChild, card, "precondition: the stream append moved the card");
fireStreamMutation();
assert.equal(messages.lastElementChild, card, "observer re-pins the card after a stream append");

// ── recommendations replace the pending row, still at the tail ──────────
emit("ext.advisor.recommendations", {
  sessionId: "s1",
  run_id: "r1",
  options: [
    { action: "查一下北京元旦天气", reason: "跟进降温趋势" },
    { action: "看明日日程", reason: "" },
  ],
});
card = findByClass(messages, "advisor-card");
assert.ok(card, "recommendations render a card");
assert.equal(messages.lastElementChild, card, "rebuilt card is still at the tail");
const options = card.children.filter((c) => c.className === "advisor-option");
assert.equal(options.length, 2, "one row per recommendation");
assert.ok(findByClass(options[0], "advisor-option-reason"), "reason text is rendered");

// ── switching sessions clears the old card; switching back restores it ──
Clacky.ext.context.sessionId = "s2";
emit("session:agent-changed", { sessionId: "s2", agentProfile: "general" });
assert.equal(findByClass(messages, "advisor-card"), null, "other session has no card");

Clacky.ext.context.sessionId = "s1";
emit("session:agent-changed", { sessionId: "s1", agentProfile: "general" });
card = findByClass(messages, "advisor-card");
assert.ok(card, "returning to the session restores its card");
assert.equal(card.children.filter((c) => c.className === "advisor-option").length, 2,
  "restored card keeps this session's recommendations");

// ── stream wiped by history reload: the card node is re-attached at the tail
while (messages.children.length) messages.children.pop().parentNode = null;
fireStreamMutation();
assert.equal(messages.lastElementChild, card, "card survives a cleared stream");

// ── dismiss: ✕ removes the card and it does not come back on mutations ──
findByClass(card, "advisor-close").click();
assert.equal(findByClass(messages, "advisor-card"), null, "✕ removes the card");
fireStreamMutation();
assert.equal(findByClass(messages, "advisor-card"), null, "dismissed card is not resurrected");

// ── a new round's pending event brings the card back ────────────────────
emit("ext.advisor.pending", { sessionId: "s1", run_id: "r2" });
card = findByClass(messages, "advisor-card");
assert.ok(card, "next round renders the card again");
assert.equal(messages.lastElementChild, card, "new card is at the tail");

// ── a user message invalidates the previous round's card ────────────────
emit("ext.advisor.recommendations", {
  sessionId: "s1",
  run_id: "r2",
  options: [{ action: "继续查上海天气", reason: "" }],
});
assert.ok(findByClass(messages, "advisor-card"), "precondition: r2 card shown");

emit("session:user-message", { sessionId: "s1", steering: false });
assert.equal(findByClass(messages, "advisor-card"), null, "user message hides the stale card");
fireStreamMutation();
assert.equal(findByClass(messages, "advisor-card"), null, "hidden card is not resurrected by stream mutations");

// A late recommendations event for the round that just ended must not revive it.
emit("ext.advisor.recommendations", {
  sessionId: "s1",
  run_id: "r2",
  options: [{ action: "迟到的旧建议", reason: "" }],
});
assert.equal(findByClass(messages, "advisor-card"), null, "late results from the previous round are ignored");

// Unknown sessions must not throw or affect the active card.
emit("session:user-message", { sessionId: "s-unknown" });
emit("ext.advisor.pending", { sessionId: "s1", run_id: "r3" });
card = findByClass(messages, "advisor-card");
assert.ok(card, "the next round's pending event shows the card again");
assert.equal(messages.lastElementChild, card, "card returns to the tail");

console.log("advisor_card_stream_test: ok");
