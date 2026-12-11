"use strict";

// The answer check runs one model call per question in batches of five, so the
// counter can sit on the same number for a minute. Without a moving indicator
// the button reads as frozen. The icon has to become the spinner while batches
// are in flight and go back to the target when they are done.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

const start = view.indexOf("function setCheckBusy(busy)");
assert.ok(start >= 0, "missing setCheckBusy");
const setCheckBusySource = view.slice(start, view.indexOf("\n    }\n", start) + 7);

function node(kind, tag, cls) {
  return {
    kind, tag, class: cls || "",
    replaceWith(next) { this.replacedWith = next; },
  };
}

function harness() {
  const ctx = {
    checkIcon: node("svg", "target"),
    el: (tag, props) => node("el", tag, props && props.class),
    svg: (name, cls) => node("svg", name, cls),
  };
  ctx.setCheckBusy = vm.runInNewContext("(" + setCheckBusySource + ")", ctx);
  return ctx;
}

// Running: the target is radially symmetric, so it has to become a spinner.
{
  const h = harness();
  const old = h.checkIcon;
  h.setCheckBusy(true);
  assert.equal(h.checkIcon.tag, "span", "icon must be swapped for a span");
  assert.match(h.checkIcon.class, /kb-spinner/, "the span must be the spinner");
  assert.equal(old.replacedWith, h.checkIcon, "the old icon must leave the DOM");
  assert.notEqual(h.checkIcon, old, "the reference must follow the new node");
}

// Done: back to a target, using the reference the first swap stored.
{
  const h = harness();
  h.setCheckBusy(true);
  h.setCheckBusy(false);
  assert.equal(h.checkIcon.tag, "target", "icon must return to the target");
  assert.equal(h.checkIcon.kind, "svg");
}

console.log("ok");
