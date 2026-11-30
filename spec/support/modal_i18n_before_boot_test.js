"use strict";

// Regression harness for modals opened before boot's I18n.applyAll().
//
// Auth.check() runs before _revealApp(), so the access-key prompt is shown
// while the static modal markup still carries its English fallback labels
// ("Cancel" / "OK") next to an already-translated message. Modal._show() now
// translates its own overlay before revealing it; this pins that behaviour.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const webDir = path.resolve(__dirname, "../../lib/clacky/web");
const i18nSource = fs.readFileSync(path.join(webDir, "i18n.js"), "utf8");
const appSource = fs.readFileSync(path.join(webDir, "app.js"), "utf8");

const modalStart = appSource.indexOf("// ── Modal utility");
const modalEnd = appSource.indexOf("Clacky.Modal = Modal;");
assert.ok(modalStart !== -1, "app.js: Modal utility section not found");
assert.ok(modalEnd > modalStart, "app.js: Modal export not found");
const modalSource = appSource.slice(modalStart, modalEnd);

function makeElement(id) {
  const attrs = Object.create(null);
  return {
    id,
    style: {},
    dataset: {},
    classList: { add() {}, remove() {} },
    textContent: "",
    value: "",
    checked: false,
    parentNode: null,
    nextSibling: null,
    type: "text",
    setAttribute(name, value) { attrs[name] = value; },
    getAttribute(name) { return Object.prototype.hasOwnProperty.call(attrs, name) ? attrs[name] : null; },
    focus() {},
    select() {},
    querySelector() { return null; },
  };
}

const elements = new Map();
const getEl = (id) => {
  if (!elements.has(id)) elements.set(id, makeElement(id));
  return elements.get(id);
};

const okBtn = getEl("prompt-modal-ok");
const cancelBtn = getEl("prompt-modal-cancel");
okBtn.setAttribute("data-i18n", "modal.ok");
cancelBtn.setAttribute("data-i18n", "modal.cancel");
okBtn.textContent = "OK";
cancelBtn.textContent = "Cancel";

const body = {
  appendChild(el) { el.parentNode = body; return el; },
};

const context = {
  console,
  setTimeout,
  clearTimeout,
  document: {
    body,
    documentElement: {},
    querySelectorAll() { return []; },
    getElementById(id) { return getEl(id); },
  },
  window: { innerWidth: 1200 },
  navigator: { language: "zh-CN" },
  localStorage: {
    getItem() { return "zh"; },
    setItem() {},
    removeItem() {},
  },
  IME: { bindEnter() { return () => {}; } },
  Clacky: {},
};
context.globalThis = context;
context.$ = (id) => context.document.getElementById(id);

vm.createContext(context);
vm.runInContext(i18nSource, context);
vm.runInContext(modalSource + "\nClacky.Modal = Modal;", context);

const overlay = getEl("prompt-modal-overlay");
overlay.querySelectorAll = (selector) => {
  if (selector === "[data-i18n]") return [okBtn, cancelBtn];
  return [];
};

(async () => {
  assert.equal(context.Clacky.I18n.lang(), "zh", "harness should start in Chinese");

  const pending = context.Clacky.Modal.prompt("请输入访问密钥：");

  assert.equal(okBtn.textContent, "确定", "OK button should be translated before the modal is shown");
  assert.equal(cancelBtn.textContent, "取消", "Cancel button should be translated before the modal is shown");

  okBtn.onclick();
  assert.equal(await pending, null);

  // Rename dialog shares the same static-markup problem.
  const saveBtn = getEl("rename-modal-save");
  const renameCancelBtn = getEl("rename-modal-cancel");
  saveBtn.setAttribute("data-i18n", "modal.ok");
  renameCancelBtn.setAttribute("data-i18n", "modal.cancel");
  saveBtn.textContent = "OK";
  renameCancelBtn.textContent = "Cancel";
  const renameOverlay = getEl("rename-modal-overlay");
  renameOverlay.querySelectorAll = (selector) => {
    if (selector === "[data-i18n]") return [saveBtn, renameCancelBtn];
    return [];
  };

  const renamePending = context.Clacky.Modal.rename("old-name");
  assert.equal(saveBtn.textContent, "确定", "rename save button should be translated");
  assert.equal(renameCancelBtn.textContent, "取消", "rename cancel button should be translated");
  renameCancelBtn.onclick();
  assert.equal(await renamePending, null);

  console.log("modal i18n before boot: ok");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
