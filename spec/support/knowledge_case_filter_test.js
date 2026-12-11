"use strict";

// The question list is filtered in the browser, so every row that survives the
// filter still has to carry its position in the full list: edit and delete use
// that index, and a re-numbered row would hit the wrong question.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

const start = view.indexOf("const matchCases = ");
assert.ok(start >= 0, "missing matchCases");
const end = view.indexOf("\n    };", start) + "\n    };".length;
const source = view.slice(start, end);

const matchCases = vm.runInNewContext("(" + source.replace(/^const matchCases = /, "").replace(/;$/, "") + ")");

const cases = [
  { q: "振成楼为什么按八卦布局？" },
  { q: "楼里一共有多少个房间？" },
  { q: "Four water returns to the hall?" },
  { q: "林鸿超当过什么官？" },
  { q: "" },
];

const unfiltered = matchCases(cases, "");
assert.equal(unfiltered.length, cases.length, "empty query keeps every row");
assert.deepEqual(unfiltered.map(([, i]) => i), [0, 1, 2, 3, 4]);

const rooms = matchCases(cases, "房间");
assert.equal(rooms.length, 1);
assert.equal(rooms[0][0].q, "楼里一共有多少个房间？");
assert.equal(rooms[0][1], 1, "a filtered row keeps its index in the full list");

const middle = matchCases(cases, "林鸿超");
assert.deepEqual(middle.map(([, i]) => i), [3], "filtering does not renumber rows");

const padded = matchCases(cases, "  八卦  ");
assert.deepEqual(padded.map(([, i]) => i), [0], "surrounding spaces are ignored");

const upper = matchCases(cases, "FOUR WATER");
assert.deepEqual(upper.map(([, i]) => i), [2], "latin queries ignore case");

assert.deepEqual(matchCases(cases, "没有这道题"), [], "no match yields no rows");

const sparse = matchCases([{ q: "有" }, {}, null], "有");
assert.deepEqual(sparse.map(([, i]) => i), [0], "a case with no text never matches");

process.stdout.write("ok\n");
