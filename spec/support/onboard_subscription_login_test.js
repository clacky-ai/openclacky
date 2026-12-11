"use strict";

// Onboarding blocks everything behind an API key. A subscriber has no key to
// paste, so the key step must also offer the account login for providers that
// declare a subscription endpoint — otherwise those users can never get in.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/components/onboard.js"), "utf8");

// ── Behaviour: mode switch, tab values, save gate ──────────────────────────

const start = source.indexOf("let _setupProviderId");
const end   = source.indexOf("function _oauthAction");
assert.ok(start !== -1 && end > start, "onboard.js: subscription state helpers not found");

function el(extra) {
  return Object.assign({
    style: {},
    dataset: {},
    classList: { toggle: function () {} },
    querySelectorAll: function () { return []; }
  }, extra || {});
}

function load() {
  const els = {
    "setup-model":         el(),
    "setup-base-url":      el(),
    "setup-auth-tabs":     el(),
    "setup-oauth-panel":   el(),
    "setup-model-field":   el({ style: { display: "" } }),
    "setup-base-url-field": el({ style: { display: "" } }),
    "setup-api-key-field": el({ style: { display: "" } }),
    "setup-docs-hint":     el({ style: { display: "" } }),
    "setup-btn-test":      el({ disabled: false }),
    "setup-btn-test-label": el({ textContent: "" })
  };
  const cleared = [];

  const context = vm.createContext({
    clearTimeout: function (id) { cleared.push(id); },
    setTimeout: function () { return 0; },
    I18n: { t: function (k) { return k; } },
    window: {},
    document: { getElementById: function (id) { return els[id] || null; } },
    $: function (id) { return els[id] || null; },
    // Never settles: the account probe is network-bound and must not race the
    // synchronous assertions below.
    ModelOAuth: {
      status: function () { return new Promise(function () {}); },
      probe: function () { return new Promise(function () {}); }
    },
    // Declared later in the file; the slice only calls them.
    _setResult: function () {},
    _updateSetupModelDropdown: function () {},
    _updateSetupBaseUrlDropdown: function () {}
  });

  const probe = [
    "globalThis.__probe = {",
    "  setProvider: v => { _setupProviderId = v; },",
    "  setTab: v => { _authTab = v; },",
    "  tab: () => _authTab,",
    "  setProviders: v => { _providers = v; },",
    "  capable: () => _oauthCapableProvider(),",
    "  active: () => _oauthProvider(),",
    "  apply: p => _applyAuthTabValues(p),",
    "  setAuthTab: t => _setAuthTab(t),",
    "  blocked: () => _oauthSaveBlocked(),",
    "  setState: v => { _oauthState = v; },",
    "  setFlow: v => { _oauthFlow = v; },",
    "  setTimer: v => { _oauthTimer = v; },",
    "  flow: () => _oauthFlow,",
    "  timer: () => _oauthTimer,",
    "  syncPanel: () => _syncOAuthPanel(),",
    "  syncTabs: () => _syncAuthTabs()",
    "};"
  ].join("\n");

  vm.runInContext(source.slice(start, end) + "\n" + probe, context);
  return { probe: vm.runInContext("globalThis.__probe", context), els: els, cleared: cleared };
}

const { probe, els, cleared } = load();

const kimi = {
  id: "kimi",
  name: "Kimi (Moonshot)",
  base_url: "https://api.moonshot.cn/v1",
  default_model: "kimi-k3.1-pro",
  models: ["kimi-k3.1-pro"],
  oauth_connection: {
    base_url: "https://api.kimi.com/coding",
    api: "anthropic-messages",
    default_model: "kimi-for-coding",
    models: ["kimi-for-coding"],
    plan_url: "https://www.kimi.com/coding/plan"
  }
};
const plain = {
  id: "openai",
  name: "OpenAI",
  base_url: "https://api.openai.com/v1",
  default_model: "gpt-5.5",
  models: ["gpt-5.5"]
};

probe.setProviders([kimi, plain]);

// Only providers with a subscription endpoint can be signed into.
probe.setProvider("openai");
assert.equal(probe.capable(), null, "a provider without oauth_connection must not offer the login");
assert.equal(probe.active(), null, "no subscription panel for a key-only provider");

probe.setProvider("kimi");
assert.equal(probe.capable().id, "kimi", "a provider with oauth_connection must offer the login");
assert.equal(probe.active(), null, "the account panel only shows on the subscription tab");

probe.setTab("subscription");
assert.equal(probe.active().id, "kimi", "subscription tab must expose the provider");

// Flipping the tab rewrites the connection triple, so the form never shows a
// value it will not save.
probe.apply(kimi);
assert.equal(els["setup-model"].value, "kimi-for-coding", "subscription tab must load the subscription model");
assert.equal(els["setup-base-url"].value, "https://api.kimi.com/coding", "subscription tab must load the subscription endpoint");

probe.setTab("key");
probe.apply(kimi);
assert.equal(els["setup-model"].value, "kimi-k3.1-pro", "key tab must restore the preset model");
assert.equal(els["setup-base-url"].value, "https://api.moonshot.cn/v1", "key tab must restore the preset endpoint");

// The subscription fields only exist while the account is being linked.
probe.setTab("subscription");
probe.syncPanel();
assert.equal(els["setup-model-field"].style.display, "none", "subscription mode must hide the model field");
assert.equal(els["setup-api-key-field"].style.display, "none", "subscription mode must hide the key field");
assert.equal(els["setup-docs-hint"].style.display, "none", "subscription mode must hide the key guide");
assert.equal(els["setup-btn-test-label"].textContent, "onboard.key.btn.subscribe", "the action must read as a sign-in, not a key test");

probe.setTab("key");
probe.syncPanel();
assert.equal(els["setup-model-field"].style.display, "", "key mode must restore the model field");
assert.equal(els["setup-api-key-field"].style.display, "", "key mode must restore the key field");
assert.equal(els["setup-btn-test-label"].textContent, "onboard.key.btn.test", "key mode must restore the test action");

// Saving before the account is linked would come back 422 — no credential.
probe.setTab("subscription");
probe.setState("idle");
assert.equal(probe.blocked(), true, "idle must block saving");
probe.setState("checking");
assert.equal(probe.blocked(), true, "checking must block saving");
probe.setState("pending");
assert.equal(probe.blocked(), true, "pending must block saving");
probe.setState("connected");
assert.equal(probe.blocked(), false, "a linked account can be saved");
probe.setState("nokey");
assert.equal(probe.blocked(), false, "a linked account without a subscription can be saved");

// Leaving the tab drops the flow started for it.
probe.setState("pending");
probe.setFlow({ flow_id: "abc", interval: 5 });
probe.setTimer(7);
probe.setAuthTab("key");
assert.equal(probe.flow(), null, "switching the tab must forget the flow");
assert.equal(probe.timer(), null, "switching the tab must forget the timer");
assert.deepEqual(cleared, [7], "switching the tab must actually cancel the scheduled poll");

// ── Structure: the save path never tests a keyless row ─────────────────────

const testSaveStart = source.indexOf("async function _testAndSave() {");
assert.ok(testSaveStart !== -1, "onboard.js: _testAndSave not found");
const testSaveHead = source.slice(testSaveStart, source.indexOf("const btn", testSaveStart));
assert.ok(/const oauthProvider = _oauthProvider\(\);/.test(testSaveHead), "_testAndSave must check for a subscription row first");
assert.ok(testSaveHead.includes("_saveSubscription(oauthProvider)"), "a subscription row must go through the subscription save");

const subStart = source.indexOf("async function _saveSubscription(provider) {");
assert.ok(subStart !== -1, "onboard.js: _saveSubscription not found");
const subBody = source.slice(subStart, source.indexOf("function _setResult(ok, msg) {", subStart));
assert.ok(!subBody.includes("testConnection"), "a keyless subscription row has nothing to test");
assert.ok(/oauth:\s+true/.test(subBody), "the saved row must be marked as a subscription row");
assert.ok(/provider_id:\s+provider\.id/.test(subBody), "the saved row must record which provider it belongs to");
assert.ok(/api_key:\s+""/.test(subBody), "the saved row must carry no key");
assert.ok(/anthropic_format:/.test(subBody), "the saved row must follow the connection protocol");

// ── Structure: the panel exists and starts hidden ──────────────────────────

const html = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/index.html"), "utf8");
assert.ok(/id="setup-auth-tabs"[^>]*style="display:none"/.test(html), "the setup panel must ship the mode switch, hidden");
assert.ok(/<div id="setup-oauth-panel"[^>]*style="display:none"/.test(html), "the setup panel must ship the account panel, hidden");
assert.ok(html.includes('data-auth-tab="subscription"'), "the mode switch must offer the subscription tab");
assert.ok(html.includes('data-auth-tab="key"'), "the mode switch must offer the key tab");

// ── Structure: every string the save path needs is translated ──────────────

const i18n = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/i18n.js"), "utf8");
["onboard.key.btn.subscribe", "onboard.key.oauth.notConnected", "onboard.key.connected",
 "onboard.key.failed", "onboard.key.fillAll", "onboard.key.saveFailed"].forEach(function (key) {
  const hits = i18n.split('"' + key + '"').length - 1;
  assert.equal(hits, 2, key + " must be defined once per language");
});
