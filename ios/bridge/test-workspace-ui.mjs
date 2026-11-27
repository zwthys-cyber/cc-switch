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

const settings = await command("get_settings");
await command("save_settings", { settings: {
  ...settings, language: "en", firstRunNoticeConfirmed: true,
  newLayoutNoticeConfirmed: true, whatsNewSeenVersion: "4.0.44",
} });
await command("add_provider", {
  app: "claude", addToLive: false,
  provider: {
    id: "iphone-test", name: "iPhone Test",
    settingsConfig: { env: { ANTHROPIC_BASE_URL: "https://example.invalid", ANTHROPIC_AUTH_TOKEN: "sample" } },
  },
});
await command("switch_provider", { app: "claude", id: "iphone-test" });
assert.equal(await command("get_current_provider", { app: "claude" }), "iphone-test");
const exported = await fetch(`${base}/mobile-api/files/config`, { headers });
assert.equal(exported.status, 200);
assert.match(await exported.text(), /iphone-test/);

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ ...devices["iPhone 13"], locale: "en-US" });
  await page.goto(base);
  await page.locator("#mobile-token").fill(token);
  await page.locator("#mobile-connect-form button").click();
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
} finally {
  await browser.close();
}
