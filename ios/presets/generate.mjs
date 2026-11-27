import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { createServer } from "vite";
import { parse as parseToml } from "smol-toml";

const server = await createServer({
  configFile: false,
  root: fileURLToPath(new URL("../../", import.meta.url)),
  appType: "custom",
  resolve: { alias: { "@": fileURLToPath(new URL("../../src", import.meta.url)) } },
  server: { middlewareMode: true, watch: null, ws: false },
});

try {
  const { catalog } = await server.ssrLoadModule("/ios/presets/catalog.ts");
  const apps = JSON.parse(await readFile(new URL("../../tests/config/appSpecs.json", import.meta.url), "utf8"));
  assert.deepEqual(Object.keys(catalog).sort(), apps.map(({ id }) => id).sort());
  for (const [tool, entries] of Object.entries(catalog)) {
    assert(entries.length > 0, `No presets generated for ${tool}`);
    for (const entry of entries) {
      const settings = JSON.parse(entry.settings);
      if (entry.credential.path) {
        const value = entry.credential.path.reduce((record, field) => record[field], settings);
        assert.equal(value, "");
      } else {
        const config = parseToml(settings.config);
        assert.equal(config.model[config.models.default].api_key, entry.credential.tomlMarker);
        assert.equal(settings.config.split(JSON.stringify(entry.credential.tomlMarker)).length, 2);
      }
      assert.notEqual(entry.category, "official");
    }
  }
  process.stdout.write(`Verified native API-key presets for ${apps.length} tools.\n`);
  await writeFile(new URL("../App/ProviderPresets.json", import.meta.url), JSON.stringify(catalog));
} finally {
  await server.close();
}
