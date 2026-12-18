"use strict";

// Dialogs in the knowledge panel stack (the question set opens a sheet, and a
// sheet opens the question form). Every dialog listens for Escape on document,
// and one keydown reaches all those listeners in registration order — the
// dialog underneath first — even when a handler stops propagation. This loads
// the real modal() and overlaySheet() and checks that one Escape closes only
// the top-most dialog.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const view = fs.readFileSync(
  path.resolve(__dirname,
    "../../lib/clacky/default_extensions/knowledge/panels/kb/view.js"), "utf8");

function slice(from, to) {
  const start = view.indexOf(from);
  assert.ok(start >= 0, "missing " + from);
  const end = view.indexOf(to, start);
  assert.ok(end > start, "missing " + to);
  return view.slice(start, end);
}

const source = [
  slice("  const dialogs = [];", "\n  function modal("),
  slice("  function modal(extraClass, onClose, options) {", "\n  function modalHeader("),
  slice("    function overlaySheet(extraClass) {", "\n    const splitTerms"),
  "this.modal = modal; this.overlaySheet = overlaySheet;",
].join("\n");

function boot() {
  const listeners = [];
  const overlays = [];

  function makeNode(className) {
    const node = {
      className: className || "",
      children: [],
      removed: false,
      classList: { add() {}, remove() {}, toggle() {} },
      appendChild(child) { node.children.push(child); child.parent = node; return child; },
      addEventListener() {},
      remove() { node.removed = true; },
    };
    if (className === "modal-overlay kb-overlay") overlays.push(node);
    return node;
  }

  const document = {
    addEventListener(type, fn, capture) {
      if (type === "keydown") listeners.push({ fn, capture: !!capture });
    },
    removeEventListener(type, fn, capture) {
      const i = listeners.findIndex((l) => l.fn === fn && l.capture === !!capture);
      if (i >= 0) listeners.splice(i, 1);
    },
    body: { appendChild() {} },
    createElement() { return makeNode(); },
  };

  const context = {
    document,
    el: (tag, attrs, children) => {
      const node = makeNode(attrs && attrs.class);
      (children || []).forEach((c) => { if (c) node.appendChild(c); });
      return node;
    },
  };
  context.window = context;
  context.window.CustomSelect = null;

  vm.runInNewContext(source, context, { filename: "kb/view.js" });

  const press = (key) => {
    let stopped = false;
    const ev = {
      key,
      preventDefault() {},
      stopPropagation() { stopped = true; },
    };
    // Document capture listeners run first, all of them; the bubble ones run
    // only if propagation was never stopped. stopPropagation does not mute the
    // remaining listeners on the same node.
    listeners.filter((l) => l.capture).slice().forEach((l) => l.fn(ev));
    if (!stopped) listeners.filter((l) => !l.capture).slice().forEach((l) => l.fn(ev));
  };

  return {
    context,
    press,
    pressEscape: () => press("Escape"),
    openCount: () => overlays.filter((o) => !o.removed).length,
    listeners: () => listeners.length,
  };
}

// A modal with two stacked sheets on top: one Escape closes the top sheet
// only, and each further Escape peels one more layer.
{
  const t = boot();
  t.context.modal("kb-modal-recall");
  t.context.overlaySheet("kb-modal-cases");
  t.context.overlaySheet("kb-modal-case");
  assert.equal(t.openCount(), 3, "recall modal, question set and question form are open");

  t.pressEscape();
  assert.equal(t.openCount(), 2, "one Escape closes only the top sheet");
  assert.equal(t.listeners(), 2, "the closed sheet drops its keydown listener");

  t.pressEscape();
  assert.equal(t.openCount(), 1, "the next Escape closes the sheet underneath");
  assert.equal(t.listeners(), 1);

  t.pressEscape();
  assert.equal(t.openCount(), 0, "the last Escape closes the recall modal");
  assert.equal(t.listeners(), 0);

  t.pressEscape();
  assert.equal(t.openCount(), 0, "Escape with nothing open is a no-op");
}

// Two modal() dialogs stack the same way.
{
  const t = boot();
  const bottom = t.context.modal("kb-modal-recall");
  const top = t.context.modal("kb-modal-sm");

  t.pressEscape();
  assert.equal(top.overlay.removed, true, "the dialog on top closes");
  assert.equal(bottom.overlay.removed, false, "the dialog underneath stays open");

  t.pressEscape();
  assert.equal(bottom.overlay.removed, true, "a second Escape closes it");
}

// Closing a dialog by its own button (or the backdrop) takes it off the stack,
// so the dialog beneath becomes the top-most one again.
{
  const t = boot();
  const bottom = t.context.modal("kb-modal-recall");
  t.context.overlaySheet("kb-modal-cases");
  const top = t.context.overlaySheet("kb-modal-case");

  top.close();
  assert.equal(t.openCount(), 2, "the form closed itself");

  t.pressEscape();
  assert.equal(t.openCount(), 1, "Escape closes the sheet now on top");
  assert.equal(bottom.overlay.removed, false, "the recall modal is still open");

  t.pressEscape();
  assert.equal(bottom.overlay.removed, true, "the recall modal closes next");
}

// Other keys never close a dialog.
{
  const t = boot();
  t.context.overlaySheet("kb-modal-cases");
  t.press("Enter");
  t.press("a");
  assert.equal(t.openCount(), 1, "only Escape closes a dialog");

  t.pressEscape();
  assert.equal(t.openCount(), 0);
}

process.stdout.write("ok\n");
