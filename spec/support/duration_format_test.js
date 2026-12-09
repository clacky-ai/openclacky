"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const web = name => fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web", name), "utf8");

function iife(text, name) {
  const start = text.indexOf(`const ${name} = (() => {`);
  assert.ok(start >= 0, `missing ${name}`);
  const end = text.indexOf("\n})();", start);
  assert.ok(end > start, `unterminated ${name}`);
  return text.slice(start, end + "\n})();".length);
}

const ctx = vm.createContext({
  localStorage: { getItem: () => null, setItem() {} },
  navigator: { language: "en-US" },
  document: { documentElement: {}, querySelectorAll: () => [], dispatchEvent() {}, addEventListener() {} },
  CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init && init.detail; } },
});
vm.runInContext(iife(web("i18n.js"), "I18n"), ctx);
vm.runInContext(iife(web("utils.js"), "Duration"), ctx);

const cases = [
  [45.2, {}, "45.2s", "45.2s"],
  [0, {}, "0s", "0s"],
  [12, {}, "12s", "12s"],
  [59.9, {}, "59.9s", "59.9s"],
  [60, {}, "1m", "1 分"],
  [90, {}, "1m 30s", "1 分 30 秒"],
  [1825.4, {}, "30m 25s", "30 分 25 秒"],
  [3599, {}, "59m 59s", "59 分 59 秒"],
  [3600, {}, "1h", "1 小时"],
  [7500, {}, "2h 5m", "2 小时 5 分"],
  [59.96, {}, "1m", "1 分"],
  [3599.7, {}, "1h", "1 小时"],
  [12.4, { decimals: 0 }, "12s", "12s"],
  [12.6, { decimals: 0 }, "13s", "13s"],
];

function check(lang) {
  vm.runInContext(`I18n.setLang(${JSON.stringify(lang)})`, ctx);
  const Duration = vm.runInContext("Duration", ctx);
  for (const [seconds, options, en, zh] of cases) {
    const got = Duration.format(seconds, options);
    const want = lang === "zh" ? zh : en;
    assert.equal(got, want, `${lang}: format(${seconds}, ${JSON.stringify(options)})`);
  }
}

check("en");
check("zh");

const Duration = vm.runInContext("Duration", ctx);
assert.equal(Duration.format(null), "", "missing duration renders nothing");
assert.equal(Duration.format(NaN), "", "non-numeric duration renders nothing");
assert.equal(Duration.format(-5), "0s", "negative duration clamps to zero");

console.log("Duration format checks passed");
