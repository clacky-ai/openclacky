"use strict";

// Regression harness for the responsive sidebar collapse.
//
// At <= 768px CSS turns #sidebar into a fixed drawer. Crossing into that
// breakpoint with an open desktop sidebar must hide the drawer instead of
// letting it cover content, and widening back must restore the desktop state.
// Mobile drawer toggles are temporary and must not overwrite the persisted
// desktop visibility preference.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const appSource = fs.readFileSync(
  path.resolve(__dirname, "../../lib/clacky/web/app.js"),
  "utf8"
);

function sliceBetween(source, startMarker, endMarker, label) {
  const start = source.indexOf(startMarker);
  const end = source.indexOf(endMarker);
  assert.ok(start !== -1, `${label}: start marker not found`);
  assert.ok(end > start, `${label}: end marker not found`);
  return source.slice(start, end);
}

const sidebarSource = [
  sliceBetween(
    appSource,
    'const _SIDEBAR_HIDDEN_KEY = "clacky-sidebar-hidden";',
    "// ── Sidebar resize",
    "app.js sidebar controls"
  ),
  sliceBetween(
    appSource,
    "// On mobile: start with sidebar hidden, keeping the stored desktop",
    "// ── Mobile soft-keyboard viewport",
    "app.js sidebar init"
  ),
].join("");

function makeClassList(initial) {
  const classes = new Set(initial || []);
  return {
    add(...names) { names.forEach(name => classes.add(name)); },
    remove(...names) { names.forEach(name => classes.delete(name)); },
    contains(name) { return classes.has(name); },
    toggle(name, force) {
      const shouldAdd = force === undefined ? !classes.has(name) : Boolean(force);
      if (shouldAdd) classes.add(name);
      else classes.delete(name);
      return shouldAdd;
    },
  };
}

function createEnv({ mobile = false, storedHidden = null } = {}) {
  const sidebar = { classList: makeClassList() };
  const overlayListeners = {};
  const overlay = {
    classList: makeClassList(),
    addEventListener(type, fn) {
      (overlayListeners[type] = overlayListeners[type] || []).push(fn);
    },
  };
  const toggleListeners = {};
  const toggleButton = {
    addEventListener(type, fn) {
      (toggleListeners[type] = toggleListeners[type] || []).push(fn);
    },
  };
  const storage = new Map();
  if (storedHidden !== null) storage.set("clacky-sidebar-hidden", storedHidden);
  const mediaListeners = [];
  const media = {
    matches: mobile,
    addEventListener(type, fn) {
      if (type === "change") mediaListeners.push(fn);
    },
  };
  const elements = {
    "sidebar": sidebar,
    "sidebar-overlay": overlay,
    "btn-toggle-sidebar": toggleButton,
  };
  const window = {
    matchMedia(query) {
      assert.equal(query, "(max-width: 768px)");
      return media;
    },
  };
  const context = vm.createContext({
    window,
    localStorage: {
      getItem(key) {
        return storage.has(key) ? storage.get(key) : null;
      },
      setItem(key, value) {
        storage.set(key, String(value));
      },
    },
    $: id => elements[id] || null,
  });
  vm.runInContext(sidebarSource, context);

  return {
    sidebar,
    overlay,
    storage,
    window,
    clickToggle() {
      (toggleListeners.click || []).forEach(fn => fn());
    },
    clickOverlay() {
      (overlayListeners.click || []).forEach(fn => fn());
    },
    setMobile(next) {
      media.matches = next;
      mediaListeners.forEach(fn => fn({ matches: next }));
    },
  };
}

function assertState(env, { hidden, overlayActive, stored }) {
  assert.equal(env.sidebar.classList.contains("hidden"), hidden, "sidebar hidden state");
  assert.equal(env.overlay.classList.contains("active"), overlayActive, "overlay state");
  if (stored !== undefined) {
    if (stored === null) {
      assert.equal(env.storage.has("clacky-sidebar-hidden"), false, "stored desktop preference");
    } else {
      assert.equal(env.storage.get("clacky-sidebar-hidden"), stored, "stored desktop preference");
    }
  }
}

// ── Desktop open → narrow collapses → wide restores open ──────────────────
{
  const env = createEnv({ mobile: false, storedHidden: "0" });
  assertState(env, { hidden: false, overlayActive: false, stored: "0" });

  env.setMobile(true);
  assertState(env, { hidden: true, overlayActive: false, stored: "0" });

  env.setMobile(false);
  assertState(env, { hidden: false, overlayActive: false, stored: "0" });
}

// ── Narrow drawer toggle does not overwrite the desktop preference ────────
{
  const env = createEnv({ mobile: false, storedHidden: "0" });
  env.setMobile(true);
  assertState(env, { hidden: true, overlayActive: false, stored: "0" });

  env.clickToggle();
  assertState(env, { hidden: false, overlayActive: true, stored: "0" });

  env.clickOverlay();
  assertState(env, { hidden: true, overlayActive: false, stored: "0" });

  env.setMobile(false);
  assertState(env, { hidden: false, overlayActive: false, stored: "0" });
}

// ── Desktop closed → narrow stays closed after a temporary drawer open ────
{
  const env = createEnv({ mobile: false, storedHidden: "1" });
  assertState(env, { hidden: true, overlayActive: false, stored: "1" });

  env.setMobile(true);
  assertState(env, { hidden: true, overlayActive: false, stored: "1" });

  env.clickToggle();
  assertState(env, { hidden: false, overlayActive: true, stored: "1" });

  env.setMobile(false);
  assertState(env, { hidden: true, overlayActive: false, stored: "1" });
}

// ── Initial narrow load restores the stored desktop preference on widen ───
{
  const openEnv = createEnv({ mobile: true, storedHidden: "0" });
  assertState(openEnv, { hidden: true, overlayActive: false, stored: "0" });
  openEnv.setMobile(false);
  assertState(openEnv, { hidden: false, overlayActive: false, stored: "0" });

  const closedEnv = createEnv({ mobile: true, storedHidden: "1" });
  assertState(closedEnv, { hidden: true, overlayActive: false, stored: "1" });
  closedEnv.clickToggle();
  assertState(closedEnv, { hidden: false, overlayActive: true, stored: "1" });
  closedEnv.setMobile(false);
  assertState(closedEnv, { hidden: true, overlayActive: false, stored: "1" });
}

// ── Mobile route close keeps the desktop preference and default-open state ─
{
  const env = createEnv({ mobile: true, storedHidden: null });
  assertState(env, { hidden: true, overlayActive: false, stored: null });

  env.clickToggle();
  assertState(env, { hidden: false, overlayActive: true, stored: null });

  env.window.mobileCloseSidebar();
  assertState(env, { hidden: true, overlayActive: false, stored: null });

  env.setMobile(false);
  assertState(env, { hidden: false, overlayActive: false, stored: "0" });
}

// ── Desktop toggle still persists the user's choice ───────────────────────
{
  const env = createEnv({ mobile: false, storedHidden: "0" });

  env.clickToggle();
  assertState(env, { hidden: true, overlayActive: false, stored: "1" });

  env.clickToggle();
  assertState(env, { hidden: false, overlayActive: false, stored: "0" });
}
