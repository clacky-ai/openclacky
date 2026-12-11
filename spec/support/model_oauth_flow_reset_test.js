"use strict";

// The device flow belongs to the account it was started for. Two ways out of a
// pending state exist and both must drop the flow instead of leaving a spinner
// that can never resolve:
//   * switching the provider inside the modal (the old flow can never complete
//     against the new provider);
//   * closing the modal (nothing may keep polling in the background).

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/settings.js"), "utf8");

const start = source.indexOf("let _oauthState");
const end = source.indexOf("function _oauthHideField");
assert.ok(start !== -1 && end > start, "settings.js: oauth state helpers not found");

function load() {
  const cleared = [];
  const context = vm.createContext({
    clearTimeout: id => { cleared.push(id); },
  });
  const probe = [
    "globalThis.__probe = {",
    "  reset: _oauthReset,",
    "  state: () => _oauthState,",
    "  setState: v => { _oauthState = v; },",
    "  flow: () => _oauthFlow,",
    "  setFlow: v => { _oauthFlow = v; },",
    "  timer: () => _oauthTimer,",
    "  setTimer: v => { _oauthTimer = v; },",
    "};",
  ].join("\n");
  vm.runInContext(source.slice(start, end) + "\n" + probe, context);
  return { probe: vm.runInContext("globalThis.__probe", context), cleared };
}

const { probe, cleared } = load();

probe.setState("pending");
probe.setFlow({ flow_id: "abc", interval: 5 });
probe.setTimer(42);
probe.reset();

assert.equal(probe.state(), "idle", "reset must return the panel to idle");
assert.equal(probe.flow(), null, "reset must forget the flow id");
assert.equal(probe.timer(), null, "reset must forget the timer handle");
assert.deepEqual(cleared, [42], "reset must actually clear the scheduled poll");

probe.reset();
assert.deepEqual(cleared, [42], "reset without a timer must not clear anything");

// Provider switch: the picker handler must reset before it settles the tab,
// otherwise the previous provider's pending state is rendered for the new one.
const handlerStart = source.indexOf("onSelect: function (value) {");
assert.ok(handlerStart !== -1, "settings.js: provider picker onSelect not found");
const handler = source.slice(handlerStart, source.indexOf("_syncOAuthPanel();", handlerStart));
const resetAt = handler.indexOf("_oauthReset();");
const tabAt = handler.indexOf('_modalAuthTab = "subscription";');
assert.ok(resetAt !== -1, "provider switch must drop a flow left pending by the previous provider");
assert.ok(resetAt < tabAt, "the flow must be dropped before the tab values are applied");

// Modal close: nothing may keep polling behind a closed modal.
const closeStart = source.indexOf("function _closeModal() {");
assert.ok(closeStart !== -1, "settings.js: _closeModal not found");
const closeBody = source.slice(closeStart, source.indexOf("\n  }\n", closeStart));
assert.ok(closeBody.includes("_oauthReset();"), "closing the modal must clear a pending flow");
