"use strict";

// The search box looks at the whole knowledge base, not just the open folder,
// and each hit names the folder it lives in.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

function extract(name) {
  const start = view.indexOf(`function ${name}(`);
  assert.ok(start >= 0, `missing ${name}`);
  const end = view.indexOf("\n  }\n", start) + "\n  }".length;
  return view.slice(start, end);
}

const entries = [
  { title: "振成楼简介", source: "zcl.md", folder: "振成楼" },
  { title: "客家山歌", source: "hakkasong.txt", folder: "客家文化/山歌" },
  { title: "土楼营造", source: "Tulou.md", folder: "土楼建筑" },
  { title: "杂记", source: "notes.md", folder: "" },
];
const state = { data: { entries } };
const t = (key) => key;

const searchMatches = vm.runInNewContext("(" + extract("searchMatches") + ")", { state });
const whereLabel = vm.runInNewContext("(" + extract("whereLabel") + ")", { t });

assert.deepEqual(searchMatches("客家").map((e) => e.source), ["hakkasong.txt"],
  "documents in another root are found by folder name");
assert.deepEqual(searchMatches("tulou").map((e) => e.source), ["Tulou.md"],
  "source matches, case-insensitive");
assert.deepEqual(searchMatches("振成楼").map((e) => e.source), ["zcl.md"], "title matches");
assert.deepEqual(searchMatches("没有这个"), [], "no match yields no rows");

assert.equal(whereLabel("振成楼", ""), "振成楼", "a root-level hit names the root");
assert.equal(whereLabel("客家文化/山歌", ""), "客家文化 / 山歌", "nested paths are joined with slashes");
assert.equal(whereLabel("", ""), "unfiled", "unfiled documents still say where they are");
assert.equal(whereLabel("振成楼", "振成楼"), "", "the open folder itself needs no path");
assert.equal(whereLabel("振成楼/一层", "振成楼"), "一层", "relative to the open folder");
