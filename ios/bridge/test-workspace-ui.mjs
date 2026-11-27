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

for (const [command, args] of [
  ["get_settings", {}],
  ["get_providers", { app: "codex" }],
  ["get_mcp_servers", {}],
  ["get_installed_skills", {}],
  ["get_prompts", { app: "codex" }],
  ["list_sessions", {}],
  ["list_profiles", {}],
]) {
  const response = await invoke(command, args);
  const result = await response.json();
  assert.equal(response.status, 200, `${command}: ${JSON.stringify(result)}`);
  assert(Object.hasOwn(result, "value"), command);
}

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ ...devices["iPhone 13"], locale: "en-US" });
  await page.goto(base);
  await page.locator("#mobile-token").fill(token);
  await page.locator("#mobile-connect-form button").click();
  const tabs = page.locator(".mobile-workspace-nav");
  await tabs.waitFor({ timeout: 30000 });
  await page.screenshot({ path: "workspace-screenshots/providers.png" });
  await tabs.getByRole("button", { name: /usage|用量/i }).click();
  await tabs.getByRole("button", { name: /usage|用量/i }).and(page.locator('[aria-current="page"]')).waitFor();
  await tabs.getByRole("button", { name: /more|更多/i }).click();
  await page.getByRole("dialog").waitFor();
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390);
  await page.screenshot({ path: "workspace-screenshots/navigation.png" });
} finally {
  await browser.close();
}
