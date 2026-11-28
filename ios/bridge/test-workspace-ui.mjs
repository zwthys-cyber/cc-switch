import assert from "node:assert/strict";
import { mkdir } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const { chromium, devices } = await import(
  pathToFileURL(process.env.MOBILE_PLAYWRIGHT).href
);
const token = process.env.CC_SWITCH_MOBILE_TOKEN;
const base = "http://127.0.0.1:8766";
const headers = {
  Authorization: `Bearer ${token}`,
  "Content-Type": "application/json",
};
const invoke = (command, args = {}, auth = headers) =>
  fetch(`${base}/mobile-api/invoke`, {
    method: "POST",
    headers: auth,
    body: JSON.stringify({ command, args }),
  });

async function command(name, args) {
  const response = await invoke(name, args);
  const result = await response.json();
  assert.equal(response.status, 200, `${name}: ${JSON.stringify(result)}`);
  assert(Object.hasOwn(result, "value"), name);
  return result.value;
}

await mkdir("workspace-screenshots", { recursive: true });
for (let attempts = 0; ; attempts++) {
  try {
    const response = await fetch(`${base}/mobile-api/events`, { headers });
    if (response.ok) break;
  } catch {
    // The desktop process may still be initializing.
  }
  if (attempts >= 30) throw new Error("Desktop host did not start");
  await new Promise((resolve) => setTimeout(resolve, 1000));
}
assert.equal(
  (await invoke("get_settings", {}, { "Content-Type": "application/json" })).status,
  401,
);
assert.equal((await invoke("plugin:process|exit")).status, 400);

const invalidChat = await fetch(`${base}/mobile-api/chat`, {
  method: "POST", headers, body: JSON.stringify({ model: "invalid", messages: [] }),
});
assert.equal(invalidChat.status, 400);

for (const [name, args] of [
  ["get_providers", { app: "codex" }],
  ["get_mcp_servers", {}],
  ["get_installed_skills", {}],
  ["get_prompts", { app: "codex" }],
  ["list_sessions", {}],
  ["list_profiles", {}],
]) {
  await command(name, args);
}

const beforeUsageSettings = await command("get_settings");
await command("set_session_auto_sync_enabled", { enabled: !beforeUsageSettings.sessionAutoSyncEnabled });
const afterUsageSettings = await command("get_settings");
assert.deepEqual(afterUsageSettings, {
  ...beforeUsageSettings,
  sessionAutoSyncEnabled: !beforeUsageSettings.sessionAutoSyncEnabled,
});
await command("set_session_auto_sync_enabled", { enabled: false });
const skippedSessionSync = await command("sync_session_usage", { automatic: true });
assert.equal(skippedSessionSync.filesScanned, 0);
assert.equal(skippedSessionSync.imported, 0);
assert.deepEqual(skippedSessionSync.errors, []);
await command("set_session_auto_sync_enabled", { enabled: beforeUsageSettings.sessionAutoSyncEnabled });
const lastSessionSync = await command("get_session_usage_last_sync");
assert(lastSessionSync === null || Number.isSafeInteger(lastSessionSync));

const usageEnd = Math.floor(Date.now() / 1000);
const usageScope = { appType: "codex", startDate: usageEnd - 86400, endDate: usageEnd };
const usage = await command("get_usage_summary", usageScope);
assert.equal(typeof usage.totalRequests, "number");
assert.equal(typeof usage.totalCost, "string");
for (const name of ["get_usage_trends", "get_provider_stats", "get_model_stats"]) {
  assert(Array.isArray(await command(name, usageScope)), name);
}
const logs = await command("get_request_logs", { filters: usageScope, page: 0, pageSize: 25 });
assert(Array.isArray(logs.data));
assert.equal(logs.page, 0);
assert.equal(logs.pageSize, 25);

const modelPricing = {
  modelId: "iphone-model-fixture", displayName: "iPhone Pricing Fixture",
  inputCost: "0.125", outputCost: "0.25", cacheReadCost: "0.01", cacheCreationCost: "0.05",
};
await command("update_model_pricing", modelPricing);
const savedPricing = (await command("get_model_pricing")).find((item) => item.modelId === modelPricing.modelId);
assert.equal(savedPricing.inputCostPerMillion, modelPricing.inputCost);
assert.equal(savedPricing.cacheCreationCostPerMillion, modelPricing.cacheCreationCost);
await command("delete_model_pricing", { modelId: modelPricing.modelId });
assert(!(await command("get_model_pricing")).some((item) => item.modelId === modelPricing.modelId));
const syncSettings = (await command("get_models_dev_sync_config")).config;
await command("save_models_dev_sync_config", {
  config: {
    autoSyncEnabled: false,
    includeCommonModels: false,
    selectedModelKeys: ["iphone/custom-model"],
    excludedCommonModelKeys: ["openai/gpt-fixture"],
    lastSyncAt: 1,
    lastSyncError: "stale client state",
  },
});
const savedSync = (await command("get_models_dev_sync_config")).config;
assert.equal(savedSync.autoSyncEnabled, false);
assert.equal(savedSync.includeCommonModels, false);
assert.deepEqual(savedSync.selectedModelKeys, ["iphone/custom-model"]);
assert.deepEqual(savedSync.excludedCommonModelKeys, ["openai/gpt-fixture"]);
assert.notEqual(savedSync.lastSyncAt, 1);
assert.notEqual(savedSync.lastSyncError, "stale client state");
await command("save_models_dev_sync_config", { config: syncSettings });
const billingApp = { appType: "codex" };
const heldSource = await command("get_pricing_model_source", billingApp);
const alternateSource = heldSource === "request" ? "response" : "request";
await command("set_pricing_model_source", { ...billingApp, value: alternateSource });
assert.equal(await command("get_pricing_model_source", billingApp), alternateSource);
await command("set_pricing_model_source", { ...billingApp, value: heldSource });

const codexProxy = await command("get_proxy_config_for_app", billingApp);
const changedRetries = codexProxy.maxRetries === 2 ? 3 : 2;
await command("update_proxy_config_for_app", { config: { ...codexProxy, maxRetries: changedRetries } });
const savedProxy = await command("get_proxy_config_for_app", billingApp);
assert.equal(savedProxy.maxRetries, changedRetries);
assert.equal(savedProxy.autoFailoverEnabled, codexProxy.autoFailoverEnabled);
await command("update_proxy_config_for_app", { config: codexProxy });
assert.equal(typeof (await command("get_global_proxy_config")).listenPort, "number");
assert.equal(typeof (await command("get_proxy_status")).running, "boolean");
assert.equal(typeof (await command("get_proxy_takeover_status")).codex, "boolean");

const universal = {
  id: "iphone-universal-fixture",
  name: "iPhone Universal Fixture",
  providerType: "newapi",
  baseUrl: "https://example.invalid",
  apiKey: "fixture-key",
  apps: { claude: false, codex: true, gemini: false },
  models: { codex: { model: "fixture-model" } },
};
const projected = `universal-codex-${universal.id}`;
assert.equal(await command("upsert_universal_provider", { provider: universal }), true);
assert.equal((await command("get_universal_providers"))[universal.id].name, universal.name);
assert.equal(await command("sync_universal_provider", { id: universal.id }), true);
assert(Object.hasOwn(await command("get_providers", { app: "codex" }), projected));
assert.notEqual(await command("get_current_provider", { app: "codex" }), projected);
assert.equal(await command("delete_universal_provider", { id: universal.id }), true);
assert(!Object.hasOwn(await command("get_providers", { app: "codex" }), projected));

const repoFixture = { host: "github.com", owner: "cc-switch-test", name: "native-fixture", branch: "main", enabled: false };
const repoKey = { owner: repoFixture.owner, name: repoFixture.name };
assert.equal(await command("add_skill_repo", { repo: repoFixture }), true);
assert((await command("get_skill_repos")).some((repo) => repo.name === repoFixture.name && repo.enabled === false));
assert.deepEqual(await command("discover_repo_skills", repoKey), { skills: [], failures: [] });
assert.equal(await command("remove_skill_repo", repoKey), true);
assert(!(await command("get_skill_repos")).some((repo) => repo.name === repoFixture.name));
assert(Array.isArray((await command("get_skill_repo_tokens")).hosts));
assert(Array.isArray(await command("get_skill_backups")));
assert(Array.isArray(await command("scan_unmanaged_skills")));

const mcpFixture = {
  id: "iphone-mcp-fixture", name: "iPhone MCP Fixture", apps: {},
  server: { type: "stdio", command: "cc-switch-iphone-fixture-no-executable", args: [] },
};
await command("upsert_mcp_server", { server: mcpFixture });
const checkStart = await invoke("start_mcp_connectivity_checks", {
  serverIds: [mcpFixture.id], onResult: "__CHANNEL__:1801",
});
assert.equal(checkStart.status, 200);
const checkBatch = await checkStart.json();
const checkChannel = checkBatch.background["1801"];
assert.equal(typeof checkChannel, "number");
let checkResult;
for (let attempt = 0; attempt < 30 && !checkResult; attempt++) {
  const response = await fetch(`${base}/mobile-api/channels/${checkChannel}`, { headers });
  assert.equal(response.status, 200);
  const events = await response.json();
  checkResult = events.find(({ message }) => message.serverId === mcpFixture.id)?.message;
  if (!checkResult) await new Promise((resolve) => setTimeout(resolve, 250));
}
assert.deepEqual(checkResult, { serverId: mcpFixture.id, status: "failed" });
await command("cancel_mcp_connectivity_checks", { batchId: checkBatch.value });
assert.equal(await command("delete_mcp_server", { id: mcpFixture.id }), true);

const settings = await command("get_settings");
await command("save_settings", { settings: {
  ...settings, language: "en", firstRunNoticeConfirmed: true,
  newLayoutNoticeConfirmed: true, whatsNewSeenVersion: "4.0.44",
} });
await command("add_provider", {
  app: "claude", addToLive: false,
  provider: {
    id: "iphone-test", name: "iPhone Test",
    settingsConfig: { env: { ANTHROPIC_BASE_URL: "https://example.invalid", ANTHROPIC_AUTH_TOKEN: "sample", ANTHROPIC_MODEL: "fixture-model" } },
  },
});
await command("switch_provider", { app: "claude", id: "iphone-test" });
assert.equal(await command("get_current_provider", { app: "claude" }), "iphone-test");
const routeFixture = { appType: "claude", providerId: "iphone-test" };
assert.equal((await command("set_proxy_route", routeFixture)).kind, "remembered");
const appMode = await command("get_app_mode", { appType: "claude" });
assert.equal(appMode.mode, "direct");
assert.equal(appMode.routeProviderId, "iphone-test");
await command("set_proxy_stack_member", { ...routeFixture, enabled: true });
const stackState = await command("get_proxy_stack", { appType: "claude" });
assert(stackState.members.some((member) => member.providerId === routeFixture.providerId));
await command("set_proxy_stack_member", { ...routeFixture, enabled: false });
await command("add_to_failover_queue", routeFixture);
assert((await command("get_failover_queue", { appType: "claude" })).some((item) => item.providerId === "iphone-test"));
await command("remove_from_failover_queue", routeFixture);
assert(!(await command("get_failover_queue", { appType: "claude" })).some((item) => item.providerId === "iphone-test"));
const exported = await fetch(`${base}/mobile-api/files/config`, { headers });
assert.equal(exported.status, 200);
assert.match(await exported.text(), /iphone-test/);

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ ...devices["iPhone 13"], locale: "en-US" });
  await page.goto(base);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
  await page.screenshot({ path: "workspace-screenshots/connection.png" });
  await page.locator("#mobile-token").fill(token);
  await page.locator('#mobile-connect-form button[type="submit"]').click();
  const tabs = page.locator(".mobile-workspace-nav");
  await tabs.waitFor({ timeout: 30000 });
  await page.screenshot({ path: "workspace-screenshots/providers.png" });
  for (const name of ["Claude Code", "iPhone Test"]) {
    const heading = page.getByRole("heading", { name, exact: true });
    await heading.waitFor();
    const { width, content } = await heading.evaluate((element) => ({ width: element.clientWidth, content: element.scrollWidth }));
    assert(content <= width, `${name} needs ${content}px; has ${width}px`);
  }
  await tabs.getByRole("button", { name: /usage|用量/i }).click();
  await tabs.getByRole("button", { name: /usage|用量/i }).and(page.locator('[aria-current="page"]')).waitFor();
  await tabs.getByRole("button", { name: /more|更多/i }).click();
  const navigation = page.locator(".mobile-navigation-sheet");
  await navigation.waitFor();
  await navigation.getByText("Accounts", { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
  await page.screenshot({ path: "workspace-screenshots/navigation.png" });
  for (const name of ["MCP", "Skills", "Prompts", "Plugins", "Accounts"]) {
    await navigation.getByRole("button", { name, exact: true }).click();
    await navigation.waitFor({ state: "hidden" });
    await tabs.getByRole("button", { name: "More", exact: true }).click();
    await navigation.waitFor();
  }
  await navigation.getByRole("button", { name: "Close", exact: true }).click();
  await page.route("**/mobile-api/invoke", (route) => {
    if (route.request().postDataJSON()?.command !== "get_codex_oauth_models") return route.fallback();
    return route.fulfill({ json: { value: [{ id: "gpt-6.2-sol" }] } });
  });
  const received = [];
  await page.route("**/mobile-api/chat", async (route) => {
    received.push(route.request().postDataJSON());
    const body = ["event: delta", 'data: "测试回复"', "", "event: done", "data: {}", "", ""].join("\n");
    await route.fulfill({ contentType: "text/event-stream", body });
  });
  await tabs.getByRole("button", { name: "Chat", exact: true }).click();
  const input = page.getByRole("textbox", { name: "输入消息" });
  await input.fill("第一条消息");
  await page.getByRole("button", { name: "发送消息" }).click();
  await page.getByText("测试回复", { exact: true }).waitFor();
  await input.fill("第二条消息");
  await page.getByRole("button", { name: "发送消息" }).click();
  await page.getByText("测试回复", { exact: true }).nth(1).waitFor();
  await page.locator('.mobile-chat-message[aria-busy="true"]').waitFor({ state: "hidden" });
  assert.deepEqual(received.map(({ messages }) => messages.map(({ role }) => role)), [["user"], ["user", "assistant", "user"]]);
  await page.screenshot({ path: "workspace-screenshots/chat.png" });

  await page.addInitScript((secret) => {
    Object.defineProperty(window, "__ccSwitchNativeToken", { configurable: true, value: secret });
    Object.defineProperty(window, "webkit", { value: { messageHandlers: {
      ccSwitchWorkspace: { postMessage(action) { document.documentElement.dataset.nativeAction = action; } },
    } } });
  }, token);
  let releaseHandshake;
  const pendingHandshake = new Promise((resolve) => { releaseHandshake = resolve; });
  await page.route("**/mobile-api/events", async (route) => {
    await pendingHandshake;
    await route.fulfill({ status: 401 });
  }, { times: 1 });
  await page.reload();
  try {
    await page.getByRole("status").getByText("正在打开工作台…").waitFor();
    assert.equal(await page.locator("#mobile-token").isVisible(), false);
  } finally {
    releaseHandshake();
  }
  await page.getByRole("alert").getByText("连接令牌不正确。").waitFor();
  assert.equal(await page.locator("#mobile-token").isVisible(), false);
  await page.getByRole("button", { name: "返回连接设置" }).click();
  assert.equal(await page.locator("html").getAttribute("data-native-action"), "manage");
  await page.getByRole("button", { name: "重试", exact: true }).click();
  await tabs.waitFor();
  await page.getByText("测试回复", { exact: true }).nth(1).waitFor();
  assert.equal(await page.evaluate(() => "__ccSwitchNativeToken" in window), false);
} finally {
  await browser.close();
}
