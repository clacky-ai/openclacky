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
assert.deepEqual(reorderNames(names, "客家文化", names[names.length - 1], true),
  ["思想文化", "土楼建筑", "振成楼", "客家文化"], "dropping below the last row moves to the end");

function extractFunction(text, signature) {
  const start = text.indexOf(signature);
  assert.ok(start >= 0, `missing ${signature}`);
  const open = text.indexOf("{", start);
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if (text[i] === "{") depth++;
    else if (text[i] === "}") {
      depth--;
      if (depth === 0) return text.slice(start, i + 1);
    }
  }
  throw new Error(`unterminated ${signature}`);
}

function makeClassList() {
  const set = new Set();
  return {
    add: (...names) => names.forEach((n) => set.add(n)),
    remove: (...names) => names.forEach((n) => set.delete(n)),
    toggle(n, on) {
      if (on === undefined) {
        if (set.has(n)) { set.delete(n); return false; }
        set.add(n);
        return true;
      }
      if (on) set.add(n); else set.delete(n);
      return on;
    },
    contains: (n) => set.has(n),
  };
}

function makeRow(top, height) {
  const listeners = {};
  return {
    draggable: false,
    classList: makeClassList(),
    listeners,
    getBoundingClientRect: () => ({ top, height }),
    addEventListener(type, fn) { listeners[type] = fn; },
  };
}

function makeContainer() {
  const listeners = {};
  return {
    children: [],
    listeners,
    addEventListener(type, fn) { listeners[type] = fn; },
    appendChild(row) { this.children.push(row); },
  };
}

function makeEvent(y) {
  return {
    clientY: y,
    defaultPrevented: false,
    dataTransfer: { effectAllowed: "", dropEffect: "", setData() {} },
    preventDefault() { this.defaultPrevented = true; },
  };
}

const parentOf = (f) => (f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : "");
const nameOf = (f) => f.slice(f.lastIndexOf("/") + 1);
const savedOrders = [];
const sandbox = {
  drag: null,
  dragSettledAt: 0,
  parentOf,
  nameOf,
  childFolders: (parent) =>
    ["root/a", "root/b", "root/c"].filter((f) => parentOf(f) === parent).sort(),
  saveOrder(parent, order) { savedOrders.push({ parent, order: order.slice() }); },
};
const ctx = vm.createContext(sandbox);
vm.runInContext([
  "function reorderNames(",
  "function dragEnd(",
  "function lastSortableRow(",
  "function sortableContainer(",
  "function sortableRow(",
].map((sig) => extractFunction(view, sig)).join("\n"), ctx);

const container = makeContainer();
const rowA = makeRow(0, 50);
const rowB = makeRow(50, 50);
const rowC = makeRow(100, 50);
const docRow = makeRow(150, 50);
ctx.sortableRow(rowA, "root/a", container);
container.appendChild(rowA);
ctx.sortableRow(rowB, "root/b", container);
container.appendChild(rowB);
ctx.sortableRow(rowC, "root/c", container);
container.appendChild(rowC);
container.appendChild(docRow);
ctx.sortableContainer(container);

// Drag A: lastRow skips the trailing document row.
rowA.listeners.dragstart(makeEvent(0));
assert.equal(sandbox.drag.lastRow, rowC, "last sortable row ignores trailing documents");

// Pointer below the last folder row: still a valid "move to end" target.
const tailOver = makeEvent(180);
container.listeners.dragover(tailOver);
assert.equal(tailOver.defaultPrevented, true, "tail dragover accepts the drop");
assert.equal(rowC.classList.contains("kb-drop-after"), true, "tail shows the after indicator");
assert.equal(sandbox.drag.after, true);
assert.equal(sandbox.drag.over, rowC);

const tailDrop = makeEvent(180);
container.listeners.drop(tailDrop);
assert.deepEqual(savedOrders.pop(), { parent: "root", order: ["b", "c", "a"] });
assert.equal(sandbox.drag, null, "drop ends the drag state");
assert.equal(rowC.classList.contains("kb-drop-after"), false, "indicator is cleared");

// Dragging the already-last folder into the tail is a no-op.
rowC.listeners.dragstart(makeEvent(0));
const noopOver = makeEvent(180);
container.listeners.dragover(noopOver);
assert.equal(noopOver.defaultPrevented, false, "tail ignores the last folder itself");
assert.equal(rowC.classList.contains("kb-drop-after"), false);
const noopDrop = makeEvent(180);
container.listeners.drop(noopDrop);
assert.equal(savedOrders.length, 0, "no save for an unchanged order");

// The row handlers still own the area inside a folder row.
rowC.listeners.dragstart(makeEvent(0));
const rowOver = makeEvent(10); // row A's top half
rowA.listeners.dragover(rowOver);
container.listeners.dragover(rowOver);
assert.equal(rowOver.defaultPrevented, true);
assert.equal(rowA.classList.contains("kb-drop-before"), true, "row top half still means before");
const rowDrop = makeEvent(10);
rowA.listeners.drop(rowDrop);
container.listeners.drop(rowDrop);
assert.deepEqual(savedOrders.pop(), { parent: "root", order: ["c", "a", "b"] });
assert.equal(savedOrders.length, 0, "container fallback does not save twice");
