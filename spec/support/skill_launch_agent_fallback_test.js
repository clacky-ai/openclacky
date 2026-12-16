"use strict";

// Regression harness for launching skills whose bound agents are mostly
// unavailable. The store must send all declared candidates in one request and
// turn an agent_unavailable response into a readable toast with an action.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const webDir = path.resolve(__dirname, "../../lib/clacky/web");
const storeSource = fs.readFileSync(path.join(webDir, "features/skills/store.js"), "utf8");

const strings = {
  en: {
    "tasks.sessionError": "Error creating session: ",
    "skills.try.agentDisabled": "The agent for this skill is unavailable. Enable the {{extension}} extension first, or bind an available agent to this skill.",
    "skills.try.agentUnavailable": "The agent for this skill is unavailable. Bind an available agent to this skill.",
    "skills.try.enableAction": "Enable",
  },
  zh: {
    "tasks.sessionError": "创建会话失败：",
    "skills.try.agentDisabled": "该技能所属的 Agent 已不可用，请先启用「{{extension}}」扩展，或为该技能绑定可用的 Agent",
    "skills.try.agentUnavailable": "该技能所属的 Agent 已不可用，请为该技能绑定可用的 Agent",
    "skills.try.enableAction": "去启用",
  },
};

let lang = "zh";
let startWithCalls = [];
let startWithImpl = async () => ({ id: "s1" });
const toasts = [];
const navigations = [];

const context = {
  console,
  localStorage: {
    getItem() { return null; },
    setItem() {},
    removeItem() {},
  },
  document: {
    getElementById() { return null; },
    querySelector() { return null; },
  },
  Clacky: { ext: { emit() {} } },
  WS: { ready: true, connect() {} },
  Sessions: {
    async startWith(message, options) {
      startWithCalls.push({ message, options });
      return startWithImpl(message, options);
    },
  },
  Modal: {
    toast(...args) {
      toasts.push(args);
    },
  },
  I18n: {
    lang: () => lang,
    t(key, vars) {
      let value = strings[lang][key] || key;
      if (vars) {
        for (const [name, replacement] of Object.entries(vars)) {
          value = value.replace("{{" + name + "}}", String(replacement));
        }
      }
      return value;
    },
  },
  Router: {
    navigate(...args) {
      navigations.push(args);
    },
  },
  fetch: async () => ({ ok: true, json: async () => ({}) }),
  setTimeout,
  clearTimeout,
  AbortController,
};
context.window = context;
context.globalThis = context;

vm.createContext(context);
vm.runInContext(storeSource, context);
const Skills = vm.runInContext("Skills", context);

function reset() {
  startWithCalls = [];
  startWithImpl = async () => ({ id: "s1" });
  toasts.length = 0;
  navigations.length = 0;
  lang = "zh";
}

(async () => {
  reset();
  const session = await Skills.useInstalledSkill({
    name: "oc1526-multi-skill",
    agents: ["secretary", "coding"],
  });
  assert.equal(session.id, "s1");
  assert.equal(startWithCalls.length, 1);
  assert.equal(startWithCalls[0].message, "/oc1526-multi-skill");
  assert.equal(startWithCalls[0].options.source, "skill");
  assert.equal(startWithCalls[0].options.agentProfile, null);
  assert.deepEqual(startWithCalls[0].options.agentProfiles, ["secretary", "coding"]);
  assert.equal(toasts.length, 0);

  reset();
  await Skills.useInstalledSkill({ name: "any-agent-skill", agents: ["all"] });
  assert.deepEqual(startWithCalls[0].options.agentProfiles, []);
  assert.equal(startWithCalls[0].options.agentProfile, null);

  reset();
  await Skills.useInstalledSkill("legacy-skill", "coding");
  assert.equal(startWithCalls[0].message, "/legacy-skill");
  assert.equal(startWithCalls[0].options.agentProfile, "coding");
  assert.equal(startWithCalls[0].options.agentProfiles, null);

  reset();
  startWithImpl = async () => {
    const err = new Error("No available agent profile for this session");
    err.code = "agent_unavailable";
    err.params = {
      agents: ["secretary", "coding"],
      extension: { id: "secretary", display_name: "Secretary", display_name_zh: "生活秘书" },
    };
    throw err;
  };
  const failed = await Skills.useInstalledSkill({ name: "oc1526-multi-skill", agents: ["secretary", "coding"] });
  assert.equal(failed, null);
  assert.equal(toasts.length, 1);
  assert.equal(
    toasts[0][0],
    "该技能所属的 Agent 已不可用，请先启用「生活秘书」扩展，或为该技能绑定可用的 Agent"
  );
  assert.equal(toasts[0][1], "error");
  assert.equal(toasts[0][2].duration, 8000);
  assert.equal(toasts[0][2].action.label, "去启用");
  toasts[0][2].action.onClick();
  assert.equal(navigations.length, 1);
  assert.equal(navigations[0][0], "extensions");
  assert.equal(navigations[0][1].detailId, "secretary");

  reset();
  lang = "en";
  startWithImpl = async () => {
    const err = new Error("No available agent profile for this session");
    err.code = "agent_unavailable";
    err.params = {
      agents: ["secretary"],
      extension: { id: "secretary", display_name: "Secretary", display_name_zh: "生活秘书" },
    };
    throw err;
  };
  await Skills.useInstalledSkill({ name: "oc1526-multi-skill", agents: ["secretary"] });
  assert.equal(
    toasts[0][0],
    "The agent for this skill is unavailable. Enable the Secretary extension first, or bind an available agent to this skill."
  );
  assert.equal(toasts[0][2].action.label, "Enable");

  reset();
  startWithImpl = async () => {
    const err = new Error("No available agent profile for this session");
    err.code = "agent_unavailable";
    err.params = { agents: ["missing"] };
    throw err;
  };
  await Skills.useInstalledSkill({ name: "orphan-skill", agents: ["missing"] });
  assert.equal(toasts.length, 1);
  assert.equal(toasts[0][0], "该技能所属的 Agent 已不可用，请为该技能绑定可用的 Agent");
  assert.equal(toasts[0][2], undefined);
  assert.equal(navigations.length, 0);

  reset();
  startWithImpl = async () => {
    throw new Error("boom");
  };
  await Skills.useInstalledSkill({ name: "broken-skill", agents: ["coding"] });
  assert.equal(toasts.length, 1);
  assert.equal(toasts[0][0], "创建会话失败：boom");

  console.log("skill launch agent fallback: ok");
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
