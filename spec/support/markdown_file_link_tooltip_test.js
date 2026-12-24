"use strict";

// Chat file links render only the basename as link text, so hovering has to
// reveal the full path through the shared tooltip component (data-tooltip).

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/sessions.js"), "utf8");

function extract(text, signature) {
  const start = text.indexOf(signature);
  assert.ok(start >= 0, `missing ${signature}`);
  return text.slice(start, text.indexOf("\n  }\n", start) + 5);
}

const ctx = vm.createContext({
  escapeHtml: (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;"),
});
vm.runInContext(fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/vendor/marked/marked.min.js"), "utf8"), ctx);
vm.runInContext(
  [
    'const _FENCE_LINE = /^ {0,3}(`{3,}|~{3,})(.*)$/m;',
    "function _decodeProjectRef(",
    "function _restoreProjectFileRefs(",
    "function _encodeFileUrlsInMarkdown(",
    "function _normalizeFileHref(",
    "function _filePathFromHref(",
    "function _extractMath(",
    "function _widenNestedFences(",
    "function _markedParse(",
  ]
    .map((sig) => extract(source, sig))
    .join("\n"),
  ctx
);

const render = ctx._markedParse;

assert.match(
  render("[test.md](file:///Users/leo/clacky_workspace/test.md)"),
  /<a href="file:\/\/\/Users\/leo\/clacky_workspace\/test\.md" data-tooltip="\/Users\/leo\/clacky_workspace\/test\.md"/
);

assert.match(
  render("[报告](file:///tmp/a/with%20space.pdf)"),
  /data-tooltip="\/tmp\/a\/with space\.pdf"/
);

assert.match(
  render("[file](file:///C:/foo/bar.txt)"),
  /data-tooltip="C:\/foo\/bar\.txt"/
);

const external = render("[docs](https://example.com/a)");
assert.ok(!external.includes("data-tooltip"), "non-file links get no path tooltip");

assert.match(render('[x](file:///tmp/a%22b.txt)'), /data-tooltip="\/tmp\/a&quot;b\.txt"/);
