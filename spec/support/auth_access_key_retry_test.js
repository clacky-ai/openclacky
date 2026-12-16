"use strict";

// Regression harness for the access-key prompt.
//
// Two behaviours are pinned here:
//  - a rejected key renders an error inside the dialog and keeps it open,
//    instead of closing and re-asking with an empty input (app.js's validate
//    contract plus auth.js wiring it up);
//  - a locked-out client (HTTP 429) never resolves the dialog and never lets
//    the app boot keyless. Treating a lockout as a server hiccup used to boot
//    the UI, where every API call answers 429 and the page stays blank with no
//    way back in but a reload.
//
// The probe is scripted: each scenario queues the responses /api/sessions will
// return, in order, so the assertions stay about auth.js rather than a server.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const webDir = path.resolve(__dirname, "../../lib/clacky/web");
const authSource = fs.readFileSync(path.join(webDir, "auth.js"), "utf8");

const CORRECT = "correct-key";

const strings = {
  "auth.accessKeyRequired": "请输入访问密钥：",
  "auth.accessKeyEmpty": "请输入访问密钥。",
  "auth.accessKeyInvalid": "密钥错误，请重新输入。",
  "auth.accessKeyInvalidLeft": "密钥错误，请重新输入（还可尝试 {{count}} 次）。",
  "auth.rateLimited": "尝试次数过多，请 {{seconds}} 秒后再试。",
  "auth.rateLimitedBrief": "尝试次数过多，请稍后再试。",
};

// Mirrors i18n.js#t: {{var}} placeholders are replaced with the given values.
function translate(key, vars = {}) {
  let str = Object.prototype.hasOwnProperty.call(strings, key) ? strings[key] : key;
  Object.entries(vars).forEach(([name, value]) => {
    str = str.split("{{" + name + "}}").join(String(value));
  });
  return str;
}

let cookie = "";
const store = new Map();

let probes = [];      // queued /api/sessions responses, consumed in order
let candidates = [];  // what the scripted user types in each dialog opened
let errors = [];      // error strings the dialog rendered
let opened = [];      // the initial error each dialog showed on open
let dialogs = 0;

// One scripted probe response: { status, body?, headers?, network? }.
function response(entry) {
  if (entry.network) throw new Error("network down");
  return {
    ok: entry.status >= 200 && entry.status < 300,
    status: entry.status,
    headers: { get: (name) => (entry.headers && entry.headers[name]) ?? null },
    async json() {
      if (!entry.body) throw new Error("no json body");
      return entry.body;
    },
  };
}

const context = {
  console,
  URLSearchParams,
  location: { protocol: "http:", search: "" },
  document: {
    get cookie() { return cookie; },
    set cookie(value) { cookie = value; },
    getElementById() { return null; },
  },
  localStorage: {
    getItem(key) { return store.has(key) ? store.get(key) : null; },
    setItem(key, value) { store.set(key, value); },
    removeItem(key) { store.delete(key); },
  },
  async fetch() {
    return response(probes.shift() || { status: 200 });
  },
  I18n: { t: translate },
  Clacky: {},
  // Mirrors app.js#prompt: the validator returns an error string to keep the
  // dialog open (and to render it), and only an accepted value closes it. A
  // scripted user that runs out of input models one still staring at the
  // dialog — the real dialog stays open in that case.
  Modal: {
    async prompt(message, defaultValue, options) {
      opened.push(options.error ?? null);
      const typed = candidates[dialogs++] || [];
      for (const candidate of typed) {
        const problem = await options.validate(candidate || null);
        if (!problem) return candidate;
        errors.push(problem);
      }
      return null;
    },
  },
};
context.globalThis = context;

vm.createContext(context);
vm.runInContext(authSource, context);

async function run(script) {
  cookie = "";
  store.clear();
  errors = [];
  opened = [];
  dialogs = 0;
  probes = script.probes.slice();
  candidates = (script.candidates || []).map((list) => list.slice());
  context.Clacky.Auth.reset();

  const passed = await context.Clacky.Auth.check();
  return {
    passed,
    errors,
    opened,
    probesLeft: probes.length,
    storedKey: store.has("clacky-access-key") ? store.get("clacky-access-key") : null,
  };
}

(async () => {
  // ── A rejected key explains itself and keeps the dialog open ────────────
  const retry = await run({
    probes: [{ status: 401 }, { status: 401 }, { status: 401 }, { status: 200 }],
    candidates: [["wrong-1", "wrong-2", CORRECT]],
  });

  assert.equal(retry.passed, true, "auth should pass once the right key is entered");
  assert.deepEqual(
    retry.errors,
    ["密钥错误，请重新输入。", "密钥错误，请重新输入。"],
    "every rejected key must explain itself before re-asking"
  );
  assert.deepEqual(retry.opened, [null], "the dialog must not reopen during retries");
  assert.equal(retry.storedKey, CORRECT, "only the accepted key is persisted");

  // ── Attempts left, when the server reports them ─────────────────────────
  const left = await run({
    probes: [
      { status: 401 },
      { status: 401, body: { remaining_attempts: 3 } },
      { status: 401, body: { remaining_attempts: 2 } },
      { status: 200 },
    ],
    candidates: [["wrong-1", "wrong-2", CORRECT]],
  });

  assert.equal(left.passed, true);
  assert.deepEqual(
    left.errors,
    ["密钥错误，请重新输入（还可尝试 3 次）。", "密钥错误，请重新输入（还可尝试 2 次）。"],
    "a rejected key must report how many attempts are left"
  );

  // ── Empty input is retried without probing ──────────────────────────────
  const empty = await run({
    probes: [{ status: 401 }, { status: 200 }],
    candidates: [["", CORRECT]],
  });

  assert.equal(empty.passed, true, "an empty submit is retried, not fatal");
  assert.deepEqual(empty.errors, ["请输入访问密钥。"], "empty input reports its own message");
  assert.equal(empty.probesLeft, 0, "an empty submit must not reach the server");

  // ── Server / network trouble still lets the app boot ─────────────────────
  const serverErr = await run({ probes: [{ status: 500 }] });
  assert.equal(serverErr.passed, true, "a 5xx probe must not trap the user on a blank page");
  assert.deepEqual(serverErr.opened, [], "a 5xx probe must not ask for a key it cannot verify");

  const networkErr = await run({ probes: [{ network: true }] });
  assert.equal(networkErr.passed, true, "an unreachable server must not trap the user");

  // ── Locked out at boot: ask for the key, show the countdown ─────────────
  const lockedAtBoot = await run({
    probes: [{ status: 429, body: { retry_after: 287 } }, { status: 200 }],
    candidates: [[CORRECT]],
  });

  assert.equal(lockedAtBoot.passed, true, "the right key must get through once the ban expires");
  assert.deepEqual(
    lockedAtBoot.opened,
    ["尝试次数过多，请 287 秒后再试。"],
    "the lockout must be explained as soon as the dialog opens"
  );

  // ── Locked out mid-retry: the dialog survives the lockout ───────────────
  const lockedMidway = await run({
    probes: [
      { status: 401 },
      { status: 401 },
      { status: 429, body: { retry_after: 42 } },
      { status: 200 },
    ],
    candidates: [["wrong-1", "wrong-2", CORRECT]],
  });

  assert.equal(lockedMidway.passed, true);
  assert.deepEqual(
    lockedMidway.errors,
    ["密钥错误，请重新输入。", "尝试次数过多，请 42 秒后再试。"],
    "a lockout hit while retrying must keep the dialog open with a countdown"
  );
  assert.equal(lockedMidway.storedKey, CORRECT);

  // ── A lockout that does not expire must never boot keyless ──────────────
  const stuck = await run({
    probes: [{ status: 429, body: { retry_after: 300 } }],
    candidates: [[]],
  });

  assert.equal(stuck.passed, false, "booting without a key would leave a blank page");
  assert.equal(stuck.storedKey, null, "no unverified key may be persisted");

  // ── Lockout copy without a countdown ────────────────────────────────────
  const noCountdown = await run({
    probes: [{ status: 429 }, { status: 200 }],
    candidates: [[CORRECT]],
  });
  assert.deepEqual(
    noCountdown.opened,
    ["尝试次数过多，请稍后再试。"],
    "a 429 without retry_after falls back to the generic lockout copy"
  );

  const headerCountdown = await run({
    probes: [{ status: 429, headers: { "Retry-After": "60" } }, { status: 200 }],
    candidates: [[CORRECT]],
  });
  assert.deepEqual(
    headerCountdown.opened,
    ["尝试次数过多，请 60 秒后再试。"],
    "a proxy-style Retry-After header is honoured"
  );

  console.log("auth access key retry: ok");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
