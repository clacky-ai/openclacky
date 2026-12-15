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
  { title: "振成楼简介", source: "zcl.md", folder: "振成楼", path: "振成楼/振成楼简介.md" },
  { title: "客家山歌", source: "hakkasong.txt", folder: "客家文化/山歌", path: "客家文化/山歌/客家山歌.md" },
  { title: "土楼营造", source: "Tulou.md", folder: "土楼建筑", path: "土楼建筑/土楼营造.md" },
  { title: "杂记", source: "notes.md", folder: "", path: "杂记.md" },
];
const state = { data: { entries } };
const t = (key) => key;

const searchMatches = vm.runInNewContext("(" + extract("searchMatches") + ")", { state });
const pathLabel = vm.runInNewContext("(" + extract("pathLabel") + ")", { t });

assert.deepEqual(searchMatches("客家").map((e) => e.source), ["hakkasong.txt"],
  "documents in another root are found by folder name");
assert.deepEqual(searchMatches("tulou").map((e) => e.source), ["Tulou.md"],
  "source matches, case-insensitive");
assert.deepEqual(searchMatches("振成楼").map((e) => e.source), ["zcl.md"], "title matches");
assert.deepEqual(searchMatches("没有这个"), [], "no match yields no rows");

assert.equal(pathLabel(entries[0]), "振成楼 / 振成楼简介.md", "a hit shows its folder and file name");
assert.equal(pathLabel(entries[1]), "客家文化 / 山歌 / 客家山歌.md", "nested folders are joined with slashes");
assert.equal(pathLabel(entries[3]), "unfiled / 杂记.md", "unfiled documents still say where they are");
assert.equal(pathLabel({ title: "旧条目", source: "old.md", folder: "" }), "unfiled / old.md",
  "entries without a stored path fall back to folder + source");

// Full-text hits mark the query inside the snippet without innerHTML.
const highlight = vm.runInNewContext("(" + extract("highlight") + ")", {
  el: (tag, attrs) => ({ tag, attrs }),
  document: { createTextNode: (s) => ({ text: s }) },
});
const marks = Array.from(highlight("前文 振成楼\n\n后文 振成楼", "振成楼"));
assert.deepEqual(marks.map((m) => (typeof m === "string" ? m : m.attrs.text)),
  ["前文 ", "振成楼", " 后文 ", "振成楼"], "every hit is marked and whitespace is collapsed");
assert.equal(marks[1].tag, "mark", "the match renders as a mark element");
assert.deepEqual(Array.from(highlight("整段文字", "")), ["整段文字"],
  "no query leaves the snippet untouched");

// The term is the whole query phrase, so one keyword is one mark.
const phraseMarks = Array.from(highlight("走进客家山歌的世界", "客家山歌"));
assert.deepEqual(phraseMarks.map((m) => (typeof m === "string" ? m : m.attrs.text)),
  ["走进", "客家山歌", "的世界"], "a multi-character phrase is marked as one block");
assert.deepEqual(Array.from(highlight("振成楼在哪里", "振成楼在哪里？")), ["振成楼在哪里"],
  "a phrase that never appears literally marks nothing (previously the whole UI bug)");
