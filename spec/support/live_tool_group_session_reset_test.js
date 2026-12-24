"use strict";

// Clearing the message pane on session switch detaches the live tool group.
// _restoreMessages must reset the live pointers/phases, and the append helpers
// must never reuse a detached group/item.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web/sessions.js"), "utf8");

function extractBlock(text, signature) {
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

function makeContainer() {
  const c = {
    children: [],
    isConnected: true,
    appendChild(node) {
      node.parentNode = c;
      node.isConnected = true;
      c.children.push(node);
      return node;
    },
    querySelectorAll() {
      return [];
    },
    set innerHTML(v) {
      if (v === "") {
        c.children.forEach(child => { child.isConnected = false; });
        c.children = [];
      }
    },
  };
  return c;
}

const outer = makeContainer();
let currentContainer = outer;
let quoteDismissed = false;
let closedReason = null;
let completedItem = null;
let completedLast = null;
let stdoutTarget = null;

const Sessions = {
  _liveToolGroup: null,
  _liveLastToolItem: null,
};

const ctx = vm.createContext({
  Sessions,
  RenderTarget: {
    outer: () => outer,
    current: () => currentContainer,
  },
  QuoteSelect: { dismiss() { quoteDismissed = true; } },
  window: { _closeAllPhases(reason) { closedReason = reason; } },
  _renderedCreatedAt: {},
  _historyState: {},
  _userScrolledUp: true,
  _pendingStdoutLines: ["stale"],
  _makeToolGroup() {
    return { isConnected: false, items: [] };
  },
  _addToolCallToGroup(group, name, args, summary) {
    const item = { isConnected: group.isConnected, name, args, summary };
    group.items.push(item);
    return item;
  },
  _scrollToBottomIfNeeded() {},
  _isPromotedToolResult: () => false,
  _completeLastToolItem(group, result, opts) { completedLast = { group, result, opts }; },
  _collapseToolGroup() {},
  _promoteToolResult() {},
  _completeToolItem(item, result, opts) { completedItem = { item, result, opts }; },
  _applyStdoutToItem(item, lines) { stdoutTarget = { item, lines }; },
});

vm.runInContext(extractBlock(source, "function _restoreMessages("), ctx);
vm.runInContext(
  "Object.assign(Sessions, { " +
    [
      extractBlock(source, "_toolGroupCtx(container)"),
      extractBlock(source, "appendToolCall(name, args, summary)"),
      extractBlock(source, "appendToolResult(result, ui = null)"),
      extractBlock(source, "appendToolStdout(lines)"),
    ].join(", ") +
  " })",
  ctx
);

// 1. Session switch resets live stream state.
const oldGroup = { isConnected: false, items: [] };
outer.appendChild(oldGroup);
assert.equal(oldGroup.isConnected, true);
Sessions._liveToolGroup = oldGroup;
Sessions._liveLastToolItem = { isConnected: true };

ctx._restoreMessages("s1");

assert.equal(oldGroup.isConnected, false, "pane clear detaches the old group");
assert.equal(Sessions._liveToolGroup, null, "live tool group pointer is reset");
assert.equal(Sessions._liveLastToolItem, null, "live tool item pointer is reset");
assert.equal(ctx._pendingStdoutLines, null, "stale buffered stdout is dropped");
assert.equal(closedReason, "incomplete", "open phases are closed");
assert.equal(quoteDismissed, true);

// 2. The next live tool call rebuilds a connected group in the fresh pane.
Sessions.appendToolCall("terminal", { command: "echo" }, "echo");
assert.equal(outer.children.length, 1);
assert.equal(Sessions._liveToolGroup, outer.children[0]);
assert.equal(Sessions._liveToolGroup.isConnected, true, "new group is attached");
assert.equal(Sessions._liveToolGroup.items.length, 1);

// 3. Even without _restoreMessages, a detached pointer is replaced instead of
//    swallowing the event.
const staleGroup = { isConnected: false, items: [] };
const staleItem = { isConnected: false };
Sessions._liveToolGroup = staleGroup;
Sessions._liveLastToolItem = staleItem;
Sessions.appendToolCall("browser", {}, "open");
assert.equal(staleGroup.items.length, 0, "detached group receives nothing");
assert.notEqual(Sessions._liveToolGroup, staleGroup);
assert.equal(Sessions._liveToolGroup.isConnected, true);
assert.equal(Sessions._liveToolGroup.items.length, 1);

// 4. A detached result pointer falls back to the visible running tool item.
const visibleItem = {
  isConnected: true,
  status: { className: "tool-item-status running", closest() { return visibleItem; } },
};
currentContainer = Object.assign(makeContainer(), {
  querySelectorAll(sel) {
    if (sel === ".tool-item-status.running") return [visibleItem.status];
    if (sel === ".tool-item") return [visibleItem];
    return [];
  },
});
Sessions._liveToolGroup = { isConnected: false };
Sessions._liveLastToolItem = { isConnected: false };
Sessions.appendToolResult("done", null);
assert.equal(completedLast, null, "detached group is not completed");
assert.equal(completedItem.item, visibleItem, "visible running item receives the result");

// 5. Detached stdout pointer falls back to the visible tool item.
Sessions._liveLastToolItem = { isConnected: false };
Sessions.appendToolStdout(["hello"]);
assert.equal(stdoutTarget.item, visibleItem);
assert.deepEqual(stdoutTarget.lines, ["hello"]);
