import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";

const server = await createServer({
  configFile: false,
  root: fileURLToPath(new URL("../../", import.meta.url)),
  appType: "custom",
  resolve: { alias: { "@": fileURLToPath(new URL("../../src", import.meta.url)) } },
  server: { middlewareMode: true, watch: null, ws: false },
});

try {
  const { catalog } = await server.ssrLoadModule("/ios/presets/catalog.ts");
  for (const [tool, entries] of Object.entries(catalog)) {
    assert(entries.length > 0, `No presets generated for ${tool}`);
    for (const entry of entries) {
      const settings = JSON.parse(entry.settings);
      assert.equal(settings[entry.keyGroup][entry.keyField], "");
      assert.notEqual(entry.category, "official");
    }
  }
  await writeFile(new URL("../App/ProviderPresets.json", import.meta.url), JSON.stringify(catalog));
} finally {
  await server.close();
}
