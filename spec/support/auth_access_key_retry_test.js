"use strict";

// Regression harness for the access-key prompt.
//
// The dialog used to close on OK and only then probe the key, so a wrong key
// just re-opened an empty dialog (and, on localhost, always passed because the
// probe is never 401). It now validates inside the dialog: a rejected key
// returns an error string and the dialog stays open. This pins both halves —
// app.js's validate contract and auth.js wiring it up.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const webDir = path.resolve(__dirname, "../../lib/clacky/web");
const authSource = fs.readFileSync(path.join(webDir, "auth.js"), "utf8");

const CORRECT = "correct-key";
const ENTERED = ["wrong-1", "wrong-2", CORRECT];

let cookie = "";
const store = new Map();
const errors = [];
let closedWith = [];

const strings = {
  "auth.accessKeyRequired": "请输入访问密钥：",
  "auth.accessKeyEmpty": "请输入访问密钥。",
  "auth.accessKeyInvalid": "密钥错误，请重新输入。",
};

const context = {
  console,
  URLSearchParams,
  location: { protocol: "http:", search: "" },
  document: {
    get cookie() { return cookie; },
    set cookie(v) { cookie = v; },
    getElementById() { return null; },
  },
  localStorage: {
    getItem(k) { return store.has(k) ? store.get(k) : null; },
    setItem(k, v) { store.set(k, v); },
    removeItem(k) { store.delete(k); },
  },
  async fetch() {
    const ok = cookie.includes(`=${CORRECT}`);
    return { ok, status: ok ? 200 : 401 };
  },
  I18n: { t: (key) => strings[key] || key },
  Clacky: {},
  // Mirrors the real prompt: the validator must return an error string to keep
  // the dialog open, and only an accepted value closes it.
  Modal: {
    async prompt(message, defaultValue, options) {
      for (const candidate of ENTERED) {
        const problem = await options.validate(candidate || null);
        if (!problem) return candidate;
        errors.push(problem);
      }
      closedWith.push("exhausted");
      return null;
    },
  },
};
context.globalThis = context;

vm.createContext(context);
vm.runInContext(authSource, context);

(async () => {
  const passed = await context.Clacky.Auth.check();

  assert.equal(passed, true, "auth should pass once the right key is entered");
  assert.deepEqual(
    errors,
    ["密钥错误，请重新输入。", "密钥错误，请重新输入。"],
    "every rejected key must explain itself before re-asking"
  );
  assert.equal(closedWith.length, 0, "the dialog must not close on a rejected key");
  assert.equal(store.get("clacky-access-key"), CORRECT, "only the accepted key is persisted");

  // Empty input is rejected without probing, so it never counts as an attempt.
  cookie = "";
  store.clear();
  errors.length = 0;
  ENTERED.length = 0;
  ENTERED.push("", CORRECT);
  const second = await (context.Clacky.Auth.reset(), context.Clacky.Auth.check());
  assert.equal(second, true, "an empty submit is retried, not fatal");
  assert.deepEqual(errors, ["请输入访问密钥。"], "empty input reports its own message");

  console.log("auth access key retry: ok");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
