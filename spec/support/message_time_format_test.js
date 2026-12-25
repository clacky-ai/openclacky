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

function extractFunction(source, name) {
  const start = source.indexOf(`  function ${name}(`);
  assert.ok(start >= 0, `missing ${name}`);
  const end = source.indexOf("\n  }\n", start);
  assert.ok(end > start, `unterminated ${name}`);
  return source.slice(start, end + "\n  }\n".length);
}

const spans = [];
const document = {
  documentElement: {},
  querySelectorAll: selector => (selector === ".msg-time[data-ts]" ? spans : []),
  dispatchEvent() {},
  addEventListener() {},
  createElement() {
    return { className: "", textContent: "", dataset: {}, appendChild() {} };
  },
};

const ctx = vm.createContext({
  localStorage: { getItem: () => null, setItem() {} },
  navigator: { language: "en-US" },
  document,
  CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init && init.detail; } },
});

vm.runInContext(iife(web("i18n.js"), "I18n"), ctx);
const sessions = web("sessions.js");
["_msgDate", "_formatMsgTime", "_appendMsgTime", "_refreshMsgTimes"].forEach(name => {
  vm.runInContext(extractFunction(sessions, name), ctx);
});

const format = vm.runInContext("_formatMsgTime", ctx);
const append = vm.runInContext("_appendMsgTime", ctx);
const refresh = vm.runInContext("_refreshMsgTimes", ctx);

const now = new Date();
let sameYear = new Date(now.getFullYear(), 0, 15, 16, 3);
if (sameYear.getMonth() === now.getMonth() && sameYear.getDate() === now.getDate()) {
  sameYear = new Date(now.getFullYear(), 0, 16, 16, 3);
}
const sameYearMonth = sameYear.getMonth() + 1;
const sameYearDay = sameYear.getDate();
const lastYear = now.getFullYear() - 1;
const sameDay = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 16, 3);

function check(lang) {
  vm.runInContext(`I18n.setLang(${JSON.stringify(lang)})`, ctx);

  assert.equal(format(sameDay), "16:03", `${lang}: same-day keeps HH:MM`);

  const expectedSameYear = lang === "zh"
    ? `${sameYearMonth}月${sameYearDay}日 16:03`
    : `${sameYearMonth}/${sameYearDay} 16:03`;
  assert.equal(format(sameYear), expectedSameYear, `${lang}: same-year date`);

  const expectedLastYear = lang === "zh"
    ? `${lastYear}年11月13日 16:03`
    : `${lastYear}/11/13 16:03`;
  assert.equal(format(new Date(lastYear, 10, 13, 16, 3)), expectedLastYear, `${lang}: cross-year date`);

  assert.equal(format(null), "", "missing timestamp renders nothing");
  assert.equal(format("not-a-date"), "", "invalid timestamp renders nothing");
}

check("en");
check("zh");

// A rendered .msg-time span keeps its timestamp so switching language can
// rewrite the existing text in place.
vm.runInContext('I18n.setLang("en")', ctx);
const host = { appendChild(child) { spans.push(child); } };
append(host, sameYear);
const rendered = spans[0];
assert.equal(rendered.className, "msg-time");
assert.ok(rendered.dataset.ts, "the span remembers its epoch timestamp");
assert.equal(rendered.textContent, `${sameYearMonth}/${sameYearDay} 16:03`);

vm.runInContext('I18n.setLang("zh")', ctx);
refresh();
assert.equal(
  rendered.textContent,
  `${sameYearMonth}月${sameYearDay}日 16:03`,
  "language switch re-renders existing message timestamps"
);

console.log("Message time format checks passed");
