"use strict";

// Expanding a section in the PR detail (e.g. the checks row) calls paint(rt),
// which rebuilds the whole panel DOM via draw(). A freshly created .cr-body has
// scrollTop 0, so without carrying the scroll offset across the redraw the
// panel jumps back to the top on every in-view toggle.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(
  path.resolve(__dirname, "../../lib/clacky/default_extensions/code-review/panels/code-review/view.js"), "utf8");
const start = source.indexOf("  const scrollViewKey = (rt) =>");
const end = source.indexOf("  function drawPromptDialog(", start);
assert.ok(start >= 0 && end > start);

class FakeNode {
  constructor(tag, cls) {
    this.tag = tag;
    this.className = cls || "";
    this.children = [];
    this.scrollTop = 0;
  }
  appendChild(child) { this.children.push(child); return child; }
  replaceChildren() { this.children = []; }
  matches(cls) { return this.className.split(/\s+/).includes(cls); }
  querySelector(sel) {
    const cls = sel.slice(1);
    for (const child of this.children) {
      if (child.matches(cls)) return child;
      const found = child.querySelector(sel);
      if (found) return found;
    }
    return null;
  }
}

const context = {
  el: (tag, cls) => new FakeNode(tag, cls),
  t: key => key,
  headerBar: () => new FakeNode("div", "cr-header"),
  listSkeleton: () => new FakeNode("div", "cr-skeleton"),
  syncDismiss: () => {},
  drawList: (root) => root.appendChild(new FakeNode("div", "cr-body cr-list")),
  drawDetail: (root) => root.appendChild(new FakeNode("div", "cr-body cr-detail")),
};
vm.createContext(context);
vm.runInContext(source.slice(start, end), context);

const { draw } = context;
const container = new FakeNode("div", "host");
const rt = { view: "list", detail: null, detailKey: null, detailTab: "summary" };

draw(container, rt);
container.querySelector(".cr-body").scrollTop = 320;
draw(container, rt);
assert.equal(container.querySelector(".cr-body").scrollTop, 320, "same view keeps the scroll offset");

rt.detail = { number: 1 };
rt.detailKey = "acme/app:1";
draw(container, rt);
assert.equal(container.querySelector(".cr-body").scrollTop, 0, "opening a PR starts at the top");

container.querySelector(".cr-body").scrollTop = 88;
draw(container, rt);
assert.equal(container.querySelector(".cr-body").scrollTop, 88, "expanding a section keeps the scroll offset");

rt.detailTab = "files";
draw(container, rt);
assert.equal(container.querySelector(".cr-body").scrollTop, 0, "switching tabs starts at the top");

rt.detail = null;
rt.detailKey = null;
rt.view = "list";
draw(container, rt);
assert.equal(container.querySelector(".cr-body").scrollTop, 0, "returning to the list starts at the top");
