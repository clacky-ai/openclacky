"use strict";

// Minimal DOM stand-in for lib/clacky/web/components/custom-select.js.
// Covers only what the component touches: class lists, portals under <body>,
// isConnected, and element/document event dispatch.

const fs = require("fs");
const path = require("path");
const vm = require("vm");

function matches(node, selector) {
  const parts = selector.match(/\.[\w-]+|\[[\w-]+(?:="[^"]*")?\]/g) || [];
  return parts.every((part) => {
    if (part[0] === ".") return node._classes.has(part.slice(1));
    const m = part.match(/^\[([\w-]+)(?:="([^"]*)")?\]$/);
    if (!m) return false;
    return m[2] === undefined ? node.dataset[m[1]] !== undefined : node.dataset[m[1]] === m[2];
  });
}

function makeNode(tag) {
  const node = {
    tagName: tag,
    children: [],
    parentElement: null,
    style: {},
    dataset: {},
    textContent: "",
    _classes: new Set(),
    _listeners: {},
    classList: {
      add: (c) => node._classes.add(c),
      remove: (c) => node._classes.delete(c),
      contains: (c) => node._classes.has(c),
      toggle: (c, on) => {
        if (on === undefined) {
          node._classes.has(c) ? node._classes.delete(c) : node._classes.add(c);
        } else if (on) {
          node._classes.add(c);
        } else {
          node._classes.delete(c);
        }
      },
    },
    appendChild(child) {
      if (child.parentElement) child.parentElement.removeChild(child);
      child.parentElement = node;
      node.children.push(child);
      return child;
    },
    removeChild(child) {
      node.children = node.children.filter((c) => c !== child);
      child.parentElement = null;
    },
    remove() {
      if (node.parentElement) node.parentElement.removeChild(node);
    },
    get isConnected() {
      let n = node;
      while (n.parentElement) n = n.parentElement;
      return n === document.body;
    },
    getBoundingClientRect: () => ({ width: 120, height: 32, top: 10, left: 10, bottom: 42, right: 130 }),
    querySelector: (sel) => findAll(node, sel)[0] || null,
    querySelectorAll: (sel) => findAll(node, sel),
    closest(sel) {
      let n = node;
      while (n) {
        if (matches(n, sel)) return n;
        n = n.parentElement;
      }
      return null;
    },
    addEventListener(type, fn) {
      (node._listeners[type] = node._listeners[type] || []).push(fn);
    },
    dispatch(type, ev) {
      (node._listeners[type] || []).forEach((fn) => fn(ev));
    },
  };
  return node;
}

function findAll(node, selector) {
  const out = [];
  const walk = (n) => {
    n.children.forEach((child) => {
      if (matches(child, selector)) out.push(child);
      walk(child);
    });
  };
  walk(node);
  return out;
}

function maybe(fn) {
  if (fn) fn();
}

const document = makeNode("#document");
document.documentElement = makeNode("html");
document.body = makeNode("body");
document.documentElement.appendChild(document.body);

const windowListeners = {};
const window = {
  addEventListener(type, fn) {
    (windowListeners[type] = windowListeners[type] || []).push(fn);
  },
};
const FloatingDropdown = { place: () => {}, reset: () => {} };

const source = fs.readFileSync(
  path.join(__dirname, "../../lib/clacky/web/components/custom-select.js"),
  "utf8"
);
const sandbox = {
  window,
  document,
  FloatingDropdown,
  requestAnimationFrame: (fn) => fn(),
  setTimeout,
  console,
};
vm.runInNewContext(source, sandbox);

const CustomSelect = sandbox.window.CustomSelect;

function buildSelect() {
  const wrapper = makeNode("div");
  const trigger = makeNode("button");
  const value = makeNode("span");
  value.classList.add("custom-select-value");
  value.textContent = "全部主题";
  trigger.appendChild(value);
  const dropdown = makeNode("div");
  const option = makeNode("div");
  option.classList.add("custom-select-option");
  option.dataset = { value: "a", label: "主题 A" };
  dropdown.appendChild(option);
  wrapper.appendChild(trigger);
  wrapper.appendChild(dropdown);
  document.body.appendChild(wrapper);
  const instance = CustomSelect.init({ trigger, dropdown, portal: true });
  return { wrapper, trigger, dropdown, instance };
}

const clickOut = () => document.dispatch("click", { target: document.body });
const pressEscape = () => document.dispatch("keydown", { key: "Escape" });

const failures = [];
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures.push(label + ": expected " + JSON.stringify(expected) + ", got " + JSON.stringify(actual));
  console.log((ok ? "ok   " : "FAIL ") + label + " -> " + JSON.stringify(actual));
}

// 1. A dropdown opened inside a modal is portalled to <body>.
{
  const s = buildSelect();
  s.instance.open();
  check("portal moves the panel to <body>", s.dropdown.parentElement === document.body, true);
  check("opened panel is visible", s.dropdown.classList.contains("open"), true);

  // 2. The modal is removed while the panel is open; the following click that
  //    dismissed the modal must not leave the panel floating over the page.
  s.wrapper.remove();
  clickOut();
  check("panel closes when its owner is gone", s.dropdown.classList.contains("open"), false);
  check("panel leaves <body>", s.dropdown.parentElement === document.body, false);
}

// 3. Dismissing with Escape never produces a click, so the keyboard path has
//    to close the panel too.
{
  const s = buildSelect();
  s.instance.open();
  s.wrapper.remove();
  pressEscape();
  check("Escape closes an orphaned panel", s.dropdown.classList.contains("open"), false);
}

// 4. Regression guard: clicking inside an open dropdown must not close it
//    before the option handler runs.
{
  const s = buildSelect();
  s.instance.open();
  const option = s.dropdown.querySelector(".custom-select-option");
  s.dropdown.dispatch("click", {
    target: option,
    stopPropagation: () => {},
  });
  check("selecting an option stores its label", s.trigger.querySelector(".custom-select-value").textContent, "主题 A");
  check("selecting an option closes the panel", s.dropdown.classList.contains("open"), false);
}

if (failures.length) {
  console.error("\n" + failures.length + " assertion(s) failed");
  process.exit(1);
}
console.log("\nall custom-select dismiss scenarios passed");
