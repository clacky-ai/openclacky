"use strict";

// Drag reordering: a drop reports the row it landed on and which half of it,
// and the new level is computed from the siblings shown at that moment.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

const start = view.indexOf("function reorderNames(");
assert.ok(start >= 0, "missing reorderNames");
const end = view.indexOf("\n  }\n", start) + "\n  }".length;
const reorderNames = vm.runInNewContext("(" + view.slice(start, end) + ")");

const names = ["客家文化", "思想文化", "土楼建筑", "振成楼"];

assert.deepEqual(reorderNames(names, "振成楼", "客家文化", false),
  ["振成楼", "客家文化", "思想文化", "土楼建筑"], "dropped on the top half lands above");
assert.deepEqual(reorderNames(names, "客家文化", "土楼建筑", true),
  ["思想文化", "土楼建筑", "客家文化", "振成楼"], "dropped on the bottom half lands below");
assert.deepEqual(reorderNames(names, "思想文化", "思想文化", false), names,
  "dropping a row on itself changes nothing");
assert.deepEqual(reorderNames(names, "客家文化", "不存在", true), names,
  "an unknown target leaves the level alone");
assert.deepEqual(names, ["客家文化", "思想文化", "土楼建筑", "振成楼"], "the shown list is not mutated");
