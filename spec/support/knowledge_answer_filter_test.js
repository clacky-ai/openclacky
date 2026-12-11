"use strict";

// The report can hold 74 rows, and "the four that were answered wrong" is the
// only thing anyone opens after a run. The failure counters filter the list, so
// the predicate has to match exactly the rows those counters count.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

const start = view.indexOf("const visibleResults = (results) =>");
assert.ok(start >= 0, "missing visibleResults");
const bodyStart = view.indexOf("(results) =>", start);
const source = view.slice(bodyStart, view.indexOf("});", bodyStart) + 2);

const results = [{ index: 0 }, { index: 1 }, { index: 2 }, { index: 3 }];
const checks = {
  0: { verdict: "correct" },
  1: { verdict: "wrong" },
  2: { verdict: "error" },
};

function harness(answerFilter) {
  const ctx = { answerChecks: checks, answerFilter };
  ctx.visibleResults = vm.runInNewContext("(" + source + ")", ctx);
  return ctx;
}

// No filter: every recalled row stays, including the ones not graded yet.
{
  const h = harness("");
  assert.deepEqual(h.visibleResults(results), results);
}

// Wrong only: index 1. The failed call and the untouched row drop out.
{
  const h = harness("wrong");
  assert.deepEqual(h.visibleResults(results).map((r) => r.index), [1]);
}

// Failures: index 2 only.
{
  const h = harness("error");
  assert.deepEqual(h.visibleResults(results).map((r) => r.index), [2]);
}

// A filter nobody matches renders an empty list, not every row.
{
  const h = harness("wrong");
  assert.deepEqual(h.visibleResults([]), []);
}

console.log("ok");
