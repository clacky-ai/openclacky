"use strict";

// Media/OCR test results come from the server as machine codes plus params;
// settings.js translates them via I18n ("settings.media.test.<code>") and
// falls back to the raw message for unknown codes.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const web = name => fs.readFileSync(path.resolve(__dirname, "../../lib/clacky/web", name), "utf8");

function iife(text, name) {
  const start = text.indexOf(`const ${name} = (() => {`);
  assert.ok(start >= 0, `missing ${name}`);
  const end = text.indexOf("\n})();", start);
  assert.ok(end > start, `unterminated ${name}`);
  return text.slice(start, end + "\n})();".length);
}

function extractFunction(text, declaration) {
  const start = text.indexOf(`  ${declaration}`);
  assert.ok(start >= 0, `missing ${declaration}`);
  const end = text.indexOf("\n  }\n", start);
  assert.ok(end > start, `unterminated ${declaration}`);
  return text.slice(start, end + "\n  }\n".length);
}

const settingsSource = web("settings.js");
const helpers =
  extractFunction(settingsSource, "function _mediaTestMessage(") +
  "\n" +
  extractFunction(settingsSource, "async function _testMediaConfig(");

let fetchHandler = async () => { throw new Error("unexpected fetch"); };

const ctx = vm.createContext({
  console,
  localStorage: { getItem: () => null, setItem() {} },
  navigator: { language: "en-US" },
  document: { documentElement: {}, querySelectorAll: () => [], dispatchEvent() {}, addEventListener() {} },
  CustomEvent: class { constructor(type, init) { this.type = type; this.detail = init && init.detail; } },
  fetch: (...args) => fetchHandler(...args),
});

vm.runInContext(iife(web("i18n.js"), "I18n"), ctx);
vm.runInContext(helpers, ctx);

const I18n = vm.runInContext("I18n", ctx);
const mediaTestMessage = vm.runInContext("_mediaTestMessage", ctx);
const testMediaConfig = vm.runInContext("_testMediaConfig", ctx);

I18n.setLang("en");
assert.equal(
  mediaTestMessage("auth_failed", { status: 401 }, ""),
  "Authentication failed (HTTP 401). Check API key."
);
assert.equal(
  mediaTestMessage("http_error", { status: 500, message: "$& boom" }, ""),
  "HTTP 500: $& boom",
  "interpolated server text must stay verbatim"
);
assert.equal(
  mediaTestMessage("model_available", { model: "gpt-image-1" }, ""),
  "Connected. Model 'gpt-image-1' is available."
);
assert.equal(mediaTestMessage("unknown_code", {}, "raw server message"), "raw server message");
assert.equal(mediaTestMessage(null, {}, "raw server message"), "raw server message");

I18n.setLang("zh");
assert.equal(
  mediaTestMessage("auth_failed", { status: 401 }, ""),
  "认证失败（HTTP 401），请检查 API Key。"
);
assert.equal(
  mediaTestMessage("model_not_found", { model: "gpt-image-1" }, ""),
  "已连接，但该接口未提供模型「gpt-image-1」。"
);

const allCodes = [
  "auth_failed", "endpoint_not_found", "http_error", "network_error",
  "model_available", "model_not_found", "model_unverified",
  "missing_fields", "invalid_kind", "only_image_kind_supported", "unexpected_error"
];
const params = { status: 401, url: "https://x.example/models", message: "boom", model: "m" };
for (const lang of ["en", "zh"]) {
  I18n.setLang(lang);
  for (const code of allCodes) {
    const msg = mediaTestMessage(code, params, "");
    assert.ok(msg && !msg.includes("settings.media.test."), `${lang}: missing translation for ${code}`);
  }
}

async function runTest(kind, response, lang) {
  I18n.setLang(lang);
  fetchHandler = async () => response;
  return testMediaConfig(kind, { model: "gpt-image-1", base_url: "https://llm.example.com/v1", api_key: "sk-bad" });
}

(async () => {
  let result = await runTest("image", {
    ok: false,
    status: 200,
    json: async () => ({ ok: false, code: "auth_failed", params: { status: 401 } }),
  }, "zh");
  assert.equal(result.ok, false);
  assert.equal(result.message, "认证失败（HTTP 401），请检查 API Key。");

  result = await runTest("stt", {
    ok: false,
    status: 422,
    json: async () => ({ code: "invalid_kind" }),
  }, "en");
  assert.equal(result.ok, false);
  assert.equal(result.message, "Unsupported secondary model kind");

  result = await runTest("ocr", {
    ok: true,
    status: 200,
    json: async () => ({ ok: true, code: "model_unverified" }),
  }, "zh");
  assert.equal(result.ok, true);
  assert.equal(result.message, "连接成功（接口未返回模型列表，无法校验模型）");

  I18n.setLang("zh");
  fetchHandler = async () => { throw new Error("connection refused"); };
  result = await testMediaConfig("image", { model: "m", base_url: "https://x", api_key: "k" });
  assert.equal(result.ok, false);
  assert.equal(result.message, "网络错误：connection refused");

  console.log("Media test i18n checks passed");
})().catch(err => {
  console.error(err);
  process.exit(1);
});
