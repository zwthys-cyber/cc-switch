import { claudeDesktopProviderPresets } from "../../src/config/claudeDesktopProviderPresets";
import { providerPresets } from "../../src/config/claudeProviderPresets";
import { codebuddyProviderPresets } from "../../src/config/codebuddyProviderPresets";
import { codexProviderPresets } from "../../src/config/codexProviderPresets";
import { copilotProviderPresets } from "../../src/config/copilotProviderPresets";
import { dshProviderPresets } from "../../src/config/dshProviderPresets";
import { geminiProviderPresets } from "../../src/config/geminiProviderPresets";
import { grokBuildProviderPresets } from "../../src/config/grokBuildProviderPresets";
import { hermesProviderPresets } from "../../src/config/hermesProviderPresets";
import { kimiProviderPresets } from "../../src/config/kimiProviderPresets";
import { mcodeProviderPresets } from "../../src/config/mcodeProviderPresets";
import { ompProviderPresets } from "../../src/config/ompProviderPresets";
import { openclawProviderPresets } from "../../src/config/openclawProviderPresets";
import { opencodeProviderPresets } from "../../src/config/opencodeProviderPresets";
import { piProviderPresets } from "../../src/config/piProviderPresets";
import { workbuddyProviderPresets } from "../../src/config/workbuddyProviderPresets";
import { zcodeProviderPresets } from "../../src/config/zcodeProviderPresets";
import { extractCodexBaseUrl, extractCodexModelName, extractCodexWireApi } from "../../src/utils/codexConfigUtils";
import {
  buildGrokBuildConfig,
  GROK_BUILD_DEFAULT_API_BACKEND,
  GROK_BUILD_DEFAULT_CONTEXT_WINDOW,
  GROK_BUILD_DEFAULT_MODEL,
} from "../../src/utils/grokBuildConfig";

interface Preset {
  name: string;
  websiteUrl: string;
  category?: string;
  isOfficial?: boolean;
  requiresOAuth?: boolean;
  hidden?: boolean;
  providerType?: string;
  providerKey?: string;
  isCustomTemplate?: boolean;
  templateValues?: object;
  isPartner?: boolean;
  partnerPromotionKey?: string;
  icon?: string;
  iconColor?: string;
  apiFormat?: string;
}

const tomlKey = "__CC_SWITCH_IOS_PRESET_KEY__";
type Credential = { path: string[] } | { tomlMarker: string };

function supportsKey(preset: Preset) {
  return (
    preset.category !== "official" &&
    preset.category !== "cloud_provider" &&
    !preset.isOfficial &&
    !preset.requiresOAuth &&
    !preset.hidden &&
    !preset.providerType &&
    !preset.isCustomTemplate &&
    Object.keys(preset.templateValues ?? {}).every((field) => field === "apiKey")
  );
}

function encodePreset(
  preset: Preset,
  rawSettings: object,
  credential: Credential,
  meta: Record<string, unknown> = {},
) {
  const settings = structuredClone(rawSettings) as Record<string, unknown>;
  if ("path" in credential) {
    const [first, second] = credential.path;
    if (!second) {
      settings[first] = "";
    } else {
      const group = settings[first];
      const fields = group && typeof group === "object" && !Array.isArray(group) ? group : {};
      settings[first] = { ...fields, [second]: "" };
    }
  }
  return {
    name: preset.name,
    websiteUrl: preset.websiteUrl,
    category: preset.category ?? "custom",
    providerKey: preset.providerKey || undefined,
    settings: JSON.stringify(settings, null, 2),
    credential,
    metadata: JSON.stringify({
      websiteUrl: preset.websiteUrl,
      isPartner: preset.isPartner,
      icon: preset.icon,
      iconColor: preset.iconColor,
      meta: {
        apiFormat: preset.apiFormat,
        partnerPromotionKey: preset.partnerPromotionKey,
        ...meta,
      },
    }),
  };
}

function withSettings(
  presets: (Preset & { settingsConfig: object })[],
  ...path: string[]
) {
  return presets.filter(supportsKey).map((preset) =>
    encodePreset(preset, preset.settingsConfig, { path }),
  );
}

const gemini = withSettings(geminiProviderPresets, "env", "GEMINI_API_KEY");

export const catalog = {
  claude: providerPresets
    .filter(supportsKey)
    .map((preset) => {
      const field = preset.apiKeyField ?? "ANTHROPIC_AUTH_TOKEN";
      return encodePreset(preset, preset.settingsConfig, { path: ["env", field] }, { apiKeyField: field });
    }),
  "claude-desktop": claudeDesktopProviderPresets.filter(supportsKey).filter((p) => p.baseUrl).map((preset) => {
    const field = preset.apiKeyField ?? "ANTHROPIC_AUTH_TOKEN";
    const routes = Object.fromEntries((preset.modelRoutes ?? []).map((route) => [route.routeId, {
      model: preset.mode === "direct" ? route.routeId : route.upstreamModel,
      labelOverride: route.labelOverride ?? (preset.mode === "proxy" ? route.upstreamModel : undefined),
      supports1m: route.supports1m || undefined,
    }]));
    return encodePreset(preset, { env: { ANTHROPIC_BASE_URL: preset.baseUrl } }, { path: ["env", field] }, {
      claudeDesktopMode: preset.mode,
      apiFormat: preset.mode === "direct" ? "anthropic" : preset.apiFormat ?? "anthropic",
      claudeDesktopModelRoutes: routes,
    });
  }),
  codex: codexProviderPresets
    .filter((preset) => supportsKey(preset) && preset.config.trim() !== "")
    .map((preset) => encodePreset(
      preset,
      {
        auth: preset.auth,
        config: preset.config,
        ...(preset.modelCatalog?.length ? { modelCatalog: { models: preset.modelCatalog } } : {}),
      },
      { path: ["auth", "OPENAI_API_KEY"] },
      { codexChatReasoning: preset.codexChatReasoning, promptCacheRouting: preset.promptCacheRouting },
    )),
  gemini,
  agy: gemini,
  grokbuild: grokBuildProviderPresets.filter(supportsKey).flatMap((preset) => {
    const baseUrl = extractCodexBaseUrl(preset.config);
    if (!baseUrl) return [];
    const format = preset.apiFormat ?? (extractCodexWireApi(preset.config) === "chat" ? "openai_chat" : "openai_responses");
    const config = buildGrokBuildConfig({
      model: GROK_BUILD_DEFAULT_MODEL,
      upstreamModel: extractCodexModelName(preset.config) ?? GROK_BUILD_DEFAULT_MODEL,
      baseUrl,
      name: preset.name,
      apiKey: tomlKey,
      apiBackend: GROK_BUILD_DEFAULT_API_BACKEND,
      contextWindow: GROK_BUILD_DEFAULT_CONTEXT_WINDOW,
    });
    return [encodePreset(preset, { config }, { tomlMarker: tomlKey }, { apiFormat: format })];
  }),
  opencode: withSettings(opencodeProviderPresets, "options", "apiKey"),
  openclaw: withSettings(openclawProviderPresets, "apiKey"),
  hermes: withSettings(hermesProviderPresets, "api_key"),
  pi: withSettings(piProviderPresets, "apiKey"),
  omp: withSettings(ompProviderPresets, "apiKey"),
  mcode: withSettings(mcodeProviderPresets, "options", "apiKey"),
  dsh: withSettings(dshProviderPresets, "options", "apiKey"),
  kimi: withSettings(kimiProviderPresets, "provider", "api_key"),
  copilot: withSettings(copilotProviderPresets, "provider", "apiKey"),
  workbuddy: withSettings(workbuddyProviderPresets, "apiKey"),
  codebuddy: withSettings(codebuddyProviderPresets, "apiKey"),
  zcode: withSettings(zcodeProviderPresets, "options", "apiKey"),
};
