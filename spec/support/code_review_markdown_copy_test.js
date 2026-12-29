"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/default_extensions/code-review/panels/code-review/view.js"), "utf8");
const start = source.indexOf("  const markdownNode = (raw) => {");
const end = source.indexOf("  const api = {", start);
assert.ok(start >= 0 && end > start);
assert.ok(source.includes(".cr-md .code-block {"));
assert.ok(source.includes(".cr-md .code-block pre {"));

(async () => {
  let click;
  let copied;
  const classes = new Set();
  const node = { addEventListener: (name, fn) => { if (name === "click") click = fn; } };
  const button = {
    closest: () => ({ querySelector: () => ({ textContent: "git status\n" }) }),
    classList: { add: name => classes.add(name), remove: name => classes.delete(name) },
  };
  const context = {
    el: () => node,
    markdownHtml: raw => raw,
    copyText: text => { copied = text; return Promise.resolve(); },
    setTimeout: fn => { context.reset = fn; },
  };
  vm.createContext(context);
  vm.runInContext(source.slice(start, end) + "\nmarkdownNode('review');", context);
  assert.equal(node.innerHTML, "review");
  let prevented = false;
  let stopped = false;
  click({ target: { closest: selector => selector === ".code-block-copy" ? button : null }, preventDefault: () => { prevented = true; }, stopPropagation: () => { stopped = true; } });
  await Promise.resolve();
  assert.equal(copied, "git status\n");
  assert.ok(prevented && stopped);
  assert.ok(classes.has("is-copied"));
  context.reset();
  assert.ok(!classes.has("is-copied"));
  copied = null;
  click({ target: { closest: () => null } });
  assert.equal(copied, null);
})().catch(error => { console.error(error); process.exitCode = 1; });
