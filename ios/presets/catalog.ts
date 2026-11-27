import { providerPresets } from "../../src/config/claudeProviderPresets";
import { codexProviderPresets } from "../../src/config/codexProviderPresets";
import { geminiProviderPresets } from "../../src/config/geminiProviderPresets";

interface Preset {
  name: string;
  websiteUrl: string;
  category?: string;
  isOfficial?: boolean;
  requiresOAuth?: boolean;
  hidden?: boolean;
  providerType?: string;
  isPartner?: boolean;
  partnerPromotionKey?: string;
  icon?: string;
  iconColor?: string;
  apiFormat?: string;
}

function supportsKey(preset: Preset) {
  return (
    preset.category !== "official" &&
    preset.category !== "cloud_provider" &&
    !preset.isOfficial &&
    !preset.requiresOAuth &&
    !preset.hidden &&
    !preset.providerType
  );
}

function encodePreset(
  preset: Preset,
  rawSettings: object,
  keyGroup: string,
  keyField: string,
  meta: Record<string, unknown>,
) {
  const settings = structuredClone(rawSettings) as Record<string, unknown>;
  const group = settings[keyGroup];
  const fields = group && typeof group === "object" && !Array.isArray(group) ? group : {};
  settings[keyGroup] = { ...fields, [keyField]: "" };
  return {
    name: preset.name,
    websiteUrl: preset.websiteUrl,
    category: preset.category ?? "custom",
    settings: JSON.stringify(settings, null, 2),
    keyGroup,
    keyField,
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

export const catalog = {
  claude: providerPresets
    .filter((preset) => supportsKey(preset) && !Object.keys(preset.templateValues ?? {}).length)
    .map((preset) => {
      const field = preset.apiKeyField ?? "ANTHROPIC_AUTH_TOKEN";
      return encodePreset(preset, preset.settingsConfig, "env", field, { apiKeyField: field });
    }),
  codex: codexProviderPresets
    .filter((preset) => supportsKey(preset) && !preset.isCustomTemplate && preset.config.trim() !== "")
    .map((preset) => encodePreset(
      preset,
      {
        auth: preset.auth,
        config: preset.config,
        ...(preset.modelCatalog?.length ? { modelCatalog: { models: preset.modelCatalog } } : {}),
      },
      "auth",
      "OPENAI_API_KEY",
      { codexChatReasoning: preset.codexChatReasoning, promptCacheRouting: preset.promptCacheRouting },
    )),
  gemini: geminiProviderPresets
    .filter(supportsKey)
    .map((preset) => encodePreset(preset, preset.settingsConfig, "env", "GEMINI_API_KEY", {})),
};
