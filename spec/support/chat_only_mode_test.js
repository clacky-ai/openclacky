"use strict";

// Regression harness for the chat-only (精简聊天页) client behaviour.
//
// Pinned here:
//  - `_isChatHash` decides which addresses belong to the chat page; every
//    other hash is the admin entry that triggers the access-key prompt.
//  - `startChatOnlySession` creates exactly one fresh session per page load,
//    even when both boot paths (bootAfterBrand / onboard _bootUI) call it.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const webDir = path.resolve(__dirname, "../../lib/clacky/web");
const appSource = fs.readFileSync(path.join(webDir, "app.js"), "utf8");

function sliceBetween(source, startMarker, endMarker, label) {
  const start = source.indexOf(startMarker);
  const end = source.indexOf(endMarker, start);
  assert.ok(start !== -1, `${label}: start marker not found (${startMarker})`);
  assert.ok(end > start, `${label}: end marker not found (${endMarker})`);
  return source.slice(start, end);
}

// ── _isChatHash ───────────────────────────────────────────────────────────
{
  const block = sliceBetween(
    appSource,
    "const CHAT_ONLY = window.CLACKY_CHAT_ONLY === true;",
    "// ── Inject X-Lang header",
    "app.js chat-only block"
  );
  const context = vm.createContext({ window: { CLACKY_CHAT_ONLY: true } });
  vm.runInContext(block, context);
  const isChatHash = vm.runInContext("_isChatHash", context);

  const chatHashes = ["", "#", "#/", "#new", "#/new", "#new?prompt=hi", "#/new?agent=coding"];
  const adminHashes = [
    "#settings",
    "#/settings",
    "#/settings?tab=general",
    "#sessions",
    "#session/abc",
    "#extensions",
    "#new/extra",
  ];

  chatHashes.forEach((hash) => {
    assert.equal(isChatHash(hash), true, `${JSON.stringify(hash)} belongs to the chat page`);
  });
  adminHashes.forEach((hash) => {
    assert.equal(isChatHash(hash), false, `${JSON.stringify(hash)} must prompt for the admin key`);
  });
  assert.equal(isChatHash(undefined), true, "an absent hash is the chat page");
}

// ── _buildEmptyHintHtml welcome copy ──────────────────────────────────────
{
  const sessionsSource = fs.readFileSync(path.join(webDir, "sessions.js"), "utf8");
  const block = sliceBetween(
    sessionsSource,
    "function _buildEmptyHintHtml() {",
    "function _updateEmptyHint() {",
    "sessions.js empty hint"
  );

  function makeHint({ chatOnly, welcome } = {}) {
    const context = vm.createContext({
      window: { CLACKY_CHAT_ONLY: chatOnly, CLACKY_CHAT_ONLY_WELCOME: welcome },
      I18n: { t: (key) => `i18n:${key}` },
      escapeHtml: (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;"),
      _userName: null,
      _loadUserName: () => ({ then() {} }),
      _applyUserName: () => {},
    });
    vm.runInContext(block, context);
    return context._buildEmptyHintHtml();
  }

  // No env overrides → generic i18n defaults, still buttons.
  const defaults = makeHint({ chatOnly: true });
  assert.ok(defaults.includes("i18n:chat.empty.chatOnlyTitle"), "default title comes from i18n");
  assert.ok(defaults.includes("i18n:chat.empty.chatOnlySubtitle"), "default subtitle comes from i18n");
  ["1", "2", "3"].forEach((n) => {
    assert.ok(
      defaults.includes(`<button type="button" class="chat-empty-tip">i18n:chat.empty.chatOnlyTip${n}</button>`),
      `default tip ${n} is rendered as a button`
    );
  });

  // Env overrides win, including a custom prompt count.
  const custom = makeHint({
    chatOnly: true,
    welcome: { title: "Custom AI", subtitle: "Ask me", prompts: ["Q1", " Q2 ", "", "  "] },
  });
  assert.ok(custom.includes('<div class="chat-empty-title">Custom AI</div>'), "custom title is used");
  assert.ok(custom.includes('<div class="chat-empty-subtitle">Ask me</div>'), "custom subtitle is used");
  assert.equal((custom.match(/class="chat-empty-tip"/g) || []).length, 2, "blank prompts are dropped");
  assert.ok(custom.includes(">Q1</button>") && custom.includes(">Q2</button>"), "prompts are trimmed");
  assert.ok(!custom.includes("i18n:chat.empty.chatOnlyTitle"), "custom title suppresses i18n default");

  // Blank fields fall back individually; an empty prompt list falls back to defaults.
  const partial = makeHint({
    chatOnly: true,
    welcome: { title: "  ", subtitle: "", prompts: [] },
  });
  assert.ok(partial.includes("i18n:chat.empty.chatOnlyTitle"), "blank title falls back");
  assert.ok(partial.includes("i18n:chat.empty.chatOnlySubtitle"), "blank subtitle falls back");
  assert.equal((partial.match(/class="chat-empty-tip"/g) || []).length, 3, "empty prompts fall back to 3 defaults");

  // Custom copy is escaped before landing in innerHTML.
  const escaped = makeHint({
    chatOnly: true,
    welcome: { title: "<img src=x>", subtitle: "a & b", prompts: ["<b>"] },
  });
  assert.ok(escaped.includes("&lt;img src=x&gt;"), "title is escaped");
  assert.ok(escaped.includes("&lt;b&gt;</button>"), "prompt is escaped");

  // Non chat-only sessions ignore the injected welcome copy.
  const admin = makeHint({ chatOnly: false, welcome: { title: "Custom AI", prompts: ["Q1"] } });
  assert.ok(!admin.includes("Custom AI"), "admin shell keeps its own empty hint");
  assert.ok(admin.includes("i18n:chat.empty.title"), "admin shell uses the normal title");
  assert.ok(admin.includes("<ul class=\"chat-empty-tips\">"), "admin shell keeps the list layout");
}

// ── startChatOnlySession ──────────────────────────────────────────────────
{
  const block = sliceBetween(
    appSource,
    "window.startChatOnlySession = async function() {",
    "(async () => {",
    "app.js startChatOnlySession"
  );

  function makeContext({ activeId = null, failFirst = false } = {}) {
    let created = 0;
    let focused = 0;
    const context = vm.createContext({
      window: {},
      console,
      $: () => ({ focus() { focused += 1; } }),
      Sessions: {
        get activeId() { return activeId; },
        async create() {
          created += 1;
          if (failFirst && created === 1) throw new Error("boom");
          activeId = "sid-" + created;
        },
      },
    });
    vm.runInContext(block, context);
    return {
      start: () => context.window.startChatOnlySession(),
      get created() { return created; },
      get focused() { return focused; },
    };
  }

  (async () => {
    const plain = makeContext();
    await plain.start();
    await plain.start();
    assert.equal(plain.created, 1, "two boot paths must still create one session");
    assert.equal(plain.focused, 1, "the composer gets focus once the session exists");

    const existing = makeContext({ activeId: "already-there" });
    await existing.start();
    assert.equal(existing.created, 0, "an active session must not be replaced");

    const failing = makeContext({ failFirst: true });
    await failing.start();
    assert.equal(failing.created, 1, "a failed create must not loop");
  })().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}

// ── hashchange admin unlock ───────────────────────────────────────────────
// Typing #settings into the address bar of an already-loaded chat page fires
// hashchange without a reload — it must still ask for the admin key.
{
  const combined = [
    sliceBetween(
      appSource,
      "const CHAT_ONLY = window.CLACKY_CHAT_ONLY === true;",
      "// ── Inject X-Lang header",
      "app.js chat-only block"
    ),
    sliceBetween(
      appSource,
      "let _chatOnlyUnlockPending = false;",
      "(async () => {",
      "app.js _chatOnlyAdminUnlock"
    ),
    sliceBetween(
      appSource,
      "// Listen for browser back/forward",
      "// The data-management tab bar",
      "app.js hashchange listener"
    ),
  ].join("\n");

  function makeRouter({ hash, unlockOk }) {
    const handlers = {};
    const calls = { prompted: 0, reloaded: 0, replaced: null };
    const context = vm.createContext({
      window: { CLACKY_CHAT_ONLY: true, addEventListener: (type, fn) => { handlers[type] = fn; } },
      document: { addEventListener() {} },
      location: {
        hash,
        pathname: "/",
        search: "",
        reload() { calls.reloaded += 1; },
        replace(url) { calls.replaced = url; },
      },
      Auth: {
        async chatOnlyUnlock() {
          calls.prompted += 1;
          return unlockOk;
        },
      },
      console,
    });
    vm.runInContext(combined, context);
    return { handlers, calls };
  }

  const wait = () => new Promise((r) => setTimeout(r, 0));

  (async () => {
    const accepted = makeRouter({ hash: "#settings", unlockOk: true });
    accepted.handlers.hashchange();
    await wait();
    assert.equal(accepted.calls.prompted, 1, "a non-chat hash asks for the admin key");
    assert.equal(accepted.calls.reloaded, 1, "an accepted key reloads into the admin UI");

    const declined = makeRouter({ hash: "#settings", unlockOk: false });
    declined.handlers.hashchange();
    await wait();
    assert.equal(declined.calls.prompted, 1, "cancelling still counts as a prompt");
    assert.equal(declined.calls.replaced, "/", "cancelling returns to the plain chat address");
    assert.equal(declined.calls.reloaded, 0, "cancelling must not reload");

    const chat = makeRouter({ hash: "#new", unlockOk: true });
    chat.handlers.hashchange();
    await wait();
    assert.equal(chat.calls.prompted, 0, "chat hashes never prompt for a key");
  })().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
