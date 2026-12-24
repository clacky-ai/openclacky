"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const storePath = path.resolve(__dirname, "../../lib/clacky/web/features/new-session/store.js");

function boot(dirsResponse) {
  const context = {
    console, JSON, Promise, Math, Object, String, Number, Array, Date, Boolean,
    setTimeout, clearTimeout,
    localStorage: { getItem: () => null, setItem() {}, removeItem() {} },
    fetch: async (url) => {
      if (String(url) === "/api/dirs") {
        if (dirsResponse instanceof Error) return { ok: false, json: async () => ({}) };
        return { ok: true, json: async () => dirsResponse };
      }
      return { ok: false, json: async () => ({}) };
    },
  };
  context.window = context;
  context.globalThis = context;
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(storePath, "utf8"), context);
  return context.NewSessionStore;
}

async function tests() {
  {
    const Store = boot({ home: "/Users/leo", default: "/Users/leo/Documents/Codex" });
    const dir = await Store.loadDefaultDirectory();
    assert.equal(dir, "/Users/leo/Documents/Codex");
    assert.equal(Store.state.defaultDir, "/Users/leo/Documents/Codex");
  }

  {
    const Store = boot({ home: "/Users/leo/" });
    const dir = await Store.loadDefaultDirectory();
    assert.equal(dir, "/Users/leo/clacky_workspace");
  }

  {
    const Store = boot(new Error("offline"));
    const dir = await Store.loadDefaultDirectory();
    assert.equal(dir, "");
  }

  console.log("new_session_default_dir_test: ok");
}

tests().catch((e) => {
  console.error(e);
  process.exit(1);
});
