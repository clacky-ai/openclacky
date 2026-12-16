// Loads the real lib/clacky/web/components/code-editor.js in a vm context and
// checks that Escape closes the editor without leaking the keydown to a dialog
// underneath it (e.g. the knowledge recall results).
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const assert = require("assert");

const SRC = path.join(__dirname, "../../lib/clacky/web/components/code-editor.js");

function boot() {
  const scripts = [];
  const listeners = [];
  let currentOverlay = null;

  function makeEl() {
    const node = {
      textContent: "",
      innerHTML: "",
      className: "",
      style: {},
      disabled: false,
      classList: { add() {}, remove() {}, toggle() { return false; } },
      addEventListener() {},
      setAttribute() {},
      appendChild() {},
    };
    return node;
  }

  function makeOverlay() {
    return {
      id: "",
      className: "",
      innerHTML: "",
      isConnected: true,
      querySelector() { return makeEl(); },
      remove() {
        if (currentOverlay === this) currentOverlay = null;
        this.isConnected = false;
      },
    };
  }

  const head = {
    appendChild(node) {
      scripts.push(node);
      node.parentNode = head;
    },
  };
  const body = {
    appendChild(node) { node.parentNode = body; },
  };
  const document = {
    createElement(tag) {
      if (String(tag).toLowerCase() === "div") {
        const node = makeOverlay();
        currentOverlay = node;
        return node;
      }
      return { tagName: String(tag).toUpperCase(), src: "", parentNode: null };
    },
    getElementById(id) {
      return id === "code-editor-overlay" ? currentOverlay : null;
    },
    addEventListener(type, fn, capture) {
      listeners.push({ type, fn, capture: !!capture });
    },
    removeEventListener(type, fn, capture) {
      const i = listeners.findIndex(
        (l) => l.type === type && l.fn === fn && l.capture === !!capture
      );
      if (i >= 0) listeners.splice(i, 1);
    },
    head,
    body,
  };

  const context = {
    console,
    setTimeout,
    clearTimeout,
    Promise,
    Error,
    document,
    I18n: { t: key => key },
  };
  context.window = context;

  vm.createContext(context);
  vm.runInContext(fs.readFileSync(SRC, "utf8"), context, { filename: "code-editor.js" });
  return { context, scripts, listeners, CodeEditor: context.CodeEditor, document, overlay: () => currentOverlay };
}

function keydownListeners(listeners) {
  return listeners.filter((l) => l.type === "keydown");
}

function openEditor(CodeEditor, onClose) {
  CodeEditor.open({ content: "hello", title: "entry.md", onClose });
}

async function testEscapeClosesAndStopsPropagation() {
  const { listeners, CodeEditor, overlay } = boot();
  let closed = 0;

  openEditor(CodeEditor, () => { closed += 1; });
  assert.ok(overlay(), "the editor overlay is on screen");

  const handler = keydownListeners(listeners)[0];
  assert.ok(handler, "opening the editor registers a keydown listener");
  assert.equal(handler.capture, true, "Escape is caught in the capture phase");

  let stopped = false;
  handler.fn({ key: "Escape", stopPropagation() { stopped = true; } });

  assert.equal(stopped, true, "Escape must not reach a dialog underneath");
  assert.equal(closed, 1, "Escape closes the editor");
  assert.equal(overlay(), null, "the editor overlay is removed");
  assert.equal(keydownListeners(listeners).length, 0, "the listener is removed on close");
}

async function testOtherKeysDoNotClose() {
  const { listeners, CodeEditor } = boot();
  let closed = 0;
  openEditor(CodeEditor, () => { closed += 1; });

  const handler = keydownListeners(listeners)[0];
  assert.ok(handler);
  handler.fn({ key: "a", stopPropagation() {} });
  assert.equal(closed, 0, "only Escape closes the editor");
}

async function testReopenKeepsOneListener() {
  const { listeners, CodeEditor } = boot();
  const before = keydownListeners(listeners).length;
  openEditor(CodeEditor, () => {});
  openEditor(CodeEditor, () => {});
  assert.equal(before, 0);
  assert.equal(keydownListeners(listeners).length, 1, "re-opening replaces the keydown listener");
}

async function main() {
  await testEscapeClosesAndStopsPropagation();
  await testOtherKeysDoNotClose();
  await testReopenKeepsOneListener();
  console.log("code-editor escape: all checks passed");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
