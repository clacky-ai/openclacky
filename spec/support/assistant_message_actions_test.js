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
    this._textContent = "";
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
  get textContent() {
    return this._textContent + this.children.map(child => child.textContent || "").join("");
  }
  set textContent(v) {
    this._textContent = String(v ?? "");
    this.children.forEach(child => { child.parentNode = null; });
    this.children = [];
  }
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
  cloneNode(deep) {
    const copy = new Element(this.tagName);
    copy.className = this.className;
    copy._textContent = this._textContent;
    copy.innerHTML = this.innerHTML;
    copy.dataset = this.dataset;
    if (deep) {
      copy.children = this.children.map(child => {
        const cloned = child.cloneNode(true);
        cloned.parentNode = copy;
        return cloned;
      });
    }
    return copy;
  }
  contains() { return false; }
  closest() { return null; }
  focus() {}
}

function matches(node, sel) {
  return sel.split(",").some(part => {
    const single = part.trim();
    if (single.startsWith(".")) return node.classes.has(single.slice(1));
    return node.tagName === single;
  });
}

function boot(voices = [{ lang: "zh-CN", name: "Stub" }]) {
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
  const speech = {
    spoken: [],
    cancelCount: 0,
    getVoicesCount: 0,
    cancel() { this.cancelCount++; },
    speak(u) { this.spoken.push(u); },
    getVoices() { this.getVoicesCount++; return voices; },
  };
  class Utterance {
    constructor(text) { this.text = text; }
  }
  const context = {
    console, Date, Map, Set, Math, JSON, Promise, URLSearchParams, setTimeout, clearTimeout,
    document,
    speechSynthesis: speech,
    SpeechSynthesisUtterance: Utterance,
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
  return { Sessions, messages, speech, dispatch: context.__dispatcher };
}

{
  const ts = new Date(2026, 11, 16, 17, 0).getTime() / 1000;
  const { messages, speech, dispatch } = boot();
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
  const speak = bar.querySelector(".msg-speak-btn");
  assert.ok(speak, "action bar carries the read-aloud button");
  assert.ok(speak.innerHTML.includes("msg-speak-icon"), "read-aloud button renders the speaker icon");
  assert.ok(speak.innerHTML.includes("msg-speak-icon-stop"), "read-aloud button renders the stop icon");
  assert.equal(bar.children[0], copy, "copy button comes first");
  assert.equal(bar.children[1], speak, "read-aloud button follows the copy button");
  assert.equal(bar.children[2], time, "timestamp sits at the right end");
  assert.equal(speak.attrs["data-tooltip"], "chat.speak", "read-aloud button uses the shared tooltip component");
  assert.equal(speak.attrs["data-i18n-tooltip"], "chat.speak");
  assert.equal(speak.attrs.title, undefined, "read-aloud button does not rely on the native title tooltip");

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

  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 1, "clicking read aloud starts speaking");
  assert.equal(speech.spoken[0].text, "已发送。");
  assert.equal(speech.spoken[0].lang, "zh-CN");
  assert.equal(speech.spoken[0].voice.lang, "zh-CN");
  assert.ok(speak.classList.contains("is-speaking"));
  assert.equal(speak.attrs["aria-label"], "chat.stopSpeaking");
  assert.equal(speak.attrs["data-tooltip"], "chat.stopSpeaking");
  speech.spoken[0].onend();
  assert.ok(!speak.classList.contains("is-speaking"), "speaking state clears when playback ends");
  assert.equal(speak.attrs["aria-label"], "chat.speak");
  assert.equal(speak.attrs["data-tooltip"], "chat.speak");
}

{
  const { messages, speech, dispatch } = boot();
  const long = `${"甲".repeat(120)}。${"乙".repeat(120)}。`;
  dispatch({ type: "assistant_message", session_id: "s", content: long, created_at: 1797493000 });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  const speak = wrap.querySelector(".msg-speak-btn");
  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 1, "long text is queued in chunks");
  assert.ok(speech.spoken[0].text.startsWith("甲"));
  assert.ok(speak.classList.contains("is-speaking"));
  speech.spoken[0].onend();
  assert.equal(speech.spoken.length, 2, "next chunk starts after the previous finishes");
  assert.ok(speech.spoken[1].text.startsWith("乙"));
  speech.spoken[1].onend();
  assert.ok(!speak.classList.contains("is-speaking"), "state clears after the last chunk");

  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 3);
  assert.ok(speak.classList.contains("is-speaking"));
  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.cancelCount, 1, "clicking again stops playback");
  assert.ok(!speak.classList.contains("is-speaking"));
  assert.equal(speak.attrs["aria-label"], "chat.speak");
}

// macOS lists novelty voices first; read aloud must not pick them for English.
{
  const voiceFor = (content, voices) => {
    const { messages, speech, dispatch } = boot(voices);
    assert.equal(speech.getVoicesCount, 1, "voices are requested on load, before any click");
    dispatch({ type: "assistant_message", session_id: "s", content, created_at: 1797493000 });
    messages.querySelector(".msg-speak-btn").handlers.click({ stopPropagation: noop });
    return speech.spoken[0].voice?.name;
  };
  const albert = { lang: "en-US", name: "Albert" };
  const samantha = { lang: "en-US", name: "Samantha" };
  const british = { lang: "en-GB", name: "Daniel" };
  const tingting = { lang: "zh-CN", name: "Tingting" };
  const code = 'print("Hello, World!")';

  assert.equal(voiceFor(code, [british, albert, samantha, tingting]), "Samantha");
  assert.equal(voiceFor(code, [{ lang: "en_US", name: "Albert" }, { lang: "en_US", name: "Samantha (English (US))" }]),
    "Samantha (English (US))", "localized names and underscore language codes still match");
  assert.equal(voiceFor(code, [british, { lang: "en-US", name: "Microsoft David" }]), "Microsoft David",
    "without the preferred voice the first exact language match is used");
  assert.equal(voiceFor(code, [tingting, british]), "Daniel", "falls back to another English voice");
  assert.equal(voiceFor(code, []), undefined, "no voices leaves the browser default");
  assert.equal(voiceFor("你好", [albert, samantha, tingting]), "Tingting", "Chinese is unaffected");
}

// Image-only replies carry no readable text, so they must not expose read aloud.
{
  const { messages, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "![photo.png](file:///tmp/photo.png)",
    created_at: 1797493000,
  });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  assert.ok(wrap.querySelector(".msg-copy-btn"), "copy button stays available");
  assert.equal(wrap.querySelector(".msg-speak-btn"), null, "image-only reply hides read aloud");

  // Including image paths that contain parentheses.
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "![a(1).png](file:///tmp/a(1).png)",
    created_at: 1797493001,
  });
  assert.equal(messages.querySelectorAll(".msg-speak-btn").length, 0,
    "balanced parentheses in image paths are still stripped");
}

// Mixed image and text replies keep read aloud, but only the text is spoken.
{
  const { messages, speech, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "看这张图 ![photo.png](file:///tmp/photo.png)",
    created_at: 1797493000,
  });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  const speak = wrap.querySelector(".msg-speak-btn");
  assert.ok(speak, "mixed reply keeps read aloud");
  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 1);
  assert.equal(speech.spoken[0].text, "看这张图", "image filename is not spoken");
}

// Video- and audio-only replies render as media elements with no text; the
// read-aloud button must stay hidden and must never speak markup or URLs.
{
  const { messages, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: '<video controls preload="metadata" src="/api/local-image?path=file:///tmp/vid.mp4" title="vid.mp4" aria-label="vid.mp4"></video>',
    created_at: 1797493000,
  });
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: '<audio controls src="/api/local-image?path=file:///tmp/voice.wav" title="voice.wav"></audio>',
    created_at: 1797493001,
  });
  assert.equal(messages.querySelectorAll(".msg-speak-btn").length, 0,
    "video-only and audio-only replies hide read aloud");
}

// Mixed video and text replies keep read aloud, but only the text is spoken.
{
  const { messages, speech, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: '看这个视频 <video controls src="/api/local-image?path=file:///tmp/vid.mp4" title="vid.mp4"></video>',
    created_at: 1797493000,
  });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  const speak = wrap.querySelector(".msg-speak-btn");
  assert.ok(speak, "mixed video reply keeps read aloud");
  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 1);
  assert.equal(speech.spoken[0].text, "看这个视频", "video markup and filename are not spoken");
}

// Read aloud skips thinking blocks in both the rendered DOM and raw fallback.
{
  const { messages, speech, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "<think>内部推理</think>\n可见正文",
    created_at: 1797493000,
  });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  const bubble = wrap.querySelector(".msg-assistant");
  const speak = wrap.querySelector(".msg-speak-btn");
  assert.ok(speak, "reply with body exposes read aloud");
  const thoughts = new Element("details");
  thoughts.className = "thinking-block";
  thoughts.setAttribute("open", "");
  thoughts.textContent = "Thoughts内部推理";
  const body = new Element("p");
  body.textContent = "可见正文";
  bubble.replaceChildren(thoughts, body);

  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken.length, 1);
  assert.equal(speech.spoken[0].text, "可见正文",
    "rendered speech text skips thinking blocks, even when expanded");
}

{
  const { messages, speech, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "<think>内部推理</think>\n可见正文",
    created_at: 1797493000,
  });

  const wrap = messages.querySelector(".msg-assistant-wrap");
  const speak = wrap.querySelector(".msg-speak-btn");
  speak.handlers.click({ stopPropagation: noop });
  assert.equal(speech.spoken[0].text, "可见正文",
    "raw fallback speech text skips thinking blocks");
}

// Thought-only replies have nothing readable, so read aloud stays hidden.
{
  const { messages, dispatch } = boot();
  dispatch({
    type: "assistant_message",
    session_id: "s",
    content: "<think>只有内部推理</think>",
    created_at: 1797493000,
  });

  assert.equal(messages.querySelectorAll(".msg-speak-btn").length, 0,
    "thought-only reply hides read aloud");
}

console.log("assistant_message_actions_test: ok");
