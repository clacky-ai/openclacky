// Loads the real lib/clacky/web/components/code-editor.js in a vm context and
// checks the on-demand CodeMirror contract: nothing is fetched with the page,
// ensureLoaded() injects the tag once no matter how many callers ask, and a
// failed fetch can be retried.
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const assert = require("assert");

const SRC = path.join(__dirname, "../../lib/clacky/web/components/code-editor.js");

function boot() {
  const scripts = [];
  const head = {
    appendChild(node) {
      scripts.push(node);
      node.parentNode = head;
    },
  };
  const document = {
    createElement(tag) {
      return { tagName: String(tag).toUpperCase(), src: "", parentNode: null };
    },
    head,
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
  return { context, scripts, CodeEditor: context.CodeEditor };
}

async function testNothingLoadsAtParseTime() {
  const { scripts } = boot();
  assert.equal(scripts.length, 0, "loading code-editor.js must not fetch CodeMirror");
}

async function testEnsureLoadedInjectsOnce() {
  const { context, scripts, CodeEditor } = boot();

  const first = CodeEditor.ensureLoaded();
  const second = CodeEditor.ensureLoaded();
  assert.equal(scripts.length, 1, "concurrent callers must share one script tag");
  assert.equal(scripts[0].src, "/vendor/codemirror/codemirror.min.js");

  const CM = { EditorView: function EditorView() {} };
  context.CM = CM;
  scripts[0].onload();

  assert.equal(await first, CM);
  assert.equal(await second, CM);
  assert.equal(await CodeEditor.ensureLoaded(), CM, "already-loaded lookups resolve immediately");
  assert.equal(scripts.length, 1);
}

async function testFailureCanBeRetried() {
  const { scripts, CodeEditor } = boot();

  const pending = CodeEditor.ensureLoaded();
  scripts[0].onerror();
  await assert.rejects(pending, /failed to load/);

  CodeEditor.ensureLoaded().catch(() => {});
  assert.equal(scripts.length, 2, "a failed fetch must not poison later attempts");
}

async function testCreateInlineRequiresCodemirror() {
  const { CodeEditor } = boot();
  assert.throws(
    () => CodeEditor.createInline({}, {}),
    /CodeMirror is not loaded/
  );
}

async function main() {
  await testNothingLoadsAtParseTime();
  await testEnsureLoadedInjectsOnce();
  await testFailureCanBeRetried();
  await testCreateInlineRequiresCodemirror();
  console.log("code-editor lazy load: all checks passed");
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
