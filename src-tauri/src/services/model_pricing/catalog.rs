use super::{
    get_models_dev_sync_state, update_model_pricing_batch_inner, Database, ModelPricingInfo,
};
use crate::error::AppError;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::OnceLock;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PricingRules {
    limit_per_family: usize,
    providers: BTreeMap<String, Vec<String>>,
    non_text_markers: Vec<String>,
    non_text_output: Vec<String>,
}

fn rules() -> &'static PricingRules {
    static RULES: OnceLock<PricingRules> = OnceLock::new();
    RULES.get_or_init(|| {
        serde_json::from_str(include_str!("../../../../src/lib/modelsDevPricingRules.json"))
            .expect("bundled models.dev pricing rules")
    })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogEntry {
    key: String,
    provider_id: String,
    provider_name: String,
    release_date: String,
    common: bool,
    #[serde(flatten)]
    price: ModelPricingInfo,
}

pub fn read_catalog(raw: &str) -> Result<Vec<CatalogEntry>, AppError> {
    let data: BTreeMap<String, Value> = serde_json::from_str(raw)
        .map_err(|error| AppError::Message(format!("Invalid models.dev catalog: {error}")))?;
    let rules = rules();
    let mut entries = Vec::new();
    for (provider_id, provider) in data {
        let Some(models) = provider["models"].as_object() else {
            continue;
        };
        let provider_name = text(&provider["name"], &provider_id);
        for (model_id, model) in models {
            let name = text(&model["name"], model_id);
            if !is_text_model(model_id, name, model, rules) {
                continue;
            }
            let cost = &model["cost"];
            if !cost["input"].is_number() && !cost["output"].is_number() {
                continue;
            }
            let normalized = model_id.rsplit('/').next().unwrap_or_default();
            let normalized = normalized.split(':').next().unwrap_or_default();
            let normalized = normalized.trim().replace('@', "-").to_lowercase();
            let normalized = normalized
                .strip_suffix("[1m]")
                .unwrap_or(&normalized)
                .trim();
            if normalized.is_empty() {
                continue;
            }
            entries.push(CatalogEntry {
                key: format!("{provider_id}/{model_id}"),
                provider_id: provider_id.clone(),
                provider_name: provider_name.to_owned(),
                release_date: text(&model["release_date"], "").to_owned(),
                common: false,
                price: ModelPricingInfo {
                    model_id: normalized.to_owned(),
                    display_name: name.to_owned(),
                    input_cost_per_million: price(&cost["input"]),
                    output_cost_per_million: price(&cost["output"]),
                    cache_read_cost_per_million: price(&cost["cache_read"]),
                    cache_creation_cost_per_million: price(&cost["cache_write"]),
                },
            });
        }
    }
    entries.sort_by_cached_key(|entry| {
        (
            Reverse(entry.release_date.clone()),
            entry.price.display_name.to_lowercase(),
            entry.key.clone(),
        )
    });
    let mut common_count = BTreeMap::new();
    for entry in &mut entries {
        let Some(prefixes) = rules.providers.get(&entry.provider_id) else {
            continue;
        };
        let model_id = entry
            .key
            .split_once('/')
            .map_or("", |(_, id)| id)
            .to_lowercase();
        if prefixes.iter().any(|prefix| model_id.starts_with(prefix.as_str())) {
            let count = common_count.entry(entry.provider_id.clone()).or_insert(0);
            if *count < rules.limit_per_family {
                entry.common = true;
                *count += 1;
            }
        }
    }
    if entries.is_empty() {
        return Err(AppError::Message(
            "models.dev returned no usable prices".into(),
        ));
    }
    Ok(entries)
}

fn text<'a>(value: &'a Value, fallback: &'a str) -> &'a str {
    value.as_str()
        .filter(|value| !value.is_empty())
        .unwrap_or(fallback)
}

fn is_text_model(id: &str, name: &str, model: &Value, rules: &PricingRules) -> bool {
    if text(&model["status"], "").eq_ignore_ascii_case("deprecated") {
        return false;
    }
    if let Some(output) = model["modalities"]["output"].as_array() {
        let output: Vec<_> = output
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_lowercase)
            .collect();
        if !output.is_empty()
            && (!output.iter().any(|kind| kind == "text")
                || output.iter().any(|kind| rules.non_text_output.contains(kind)))
        {
            return false;
        }
    }
    let name = format!("{id} {name}").to_lowercase();
    !rules.non_text_markers.iter().any(|marker| name.contains(marker.as_str()))
}

fn price(value: &Value) -> String {
    let value = value.as_f64().unwrap_or_default();
    if !(0.0..1e12).contains(&value) || value == 0.0 {
        return "0".into();
    }
    format!("{value:.6}")
        .trim_end_matches('0')
        .trim_end_matches('.')
        .to_owned()
}

#[derive(Serialize)]
pub struct SyncResult {
    pub(super) imported: usize,
    pub(super) changed: usize,
}

pub fn apply_catalog(db: &Database, raw: &str) -> Result<SyncResult, AppError> {
    let entries = read_catalog(raw)?;
    let config = get_models_dev_sync_state(db)?.config;
    let selected: BTreeSet<_> = config.selected_model_keys.iter().map(String::as_str).collect();
    let excluded: BTreeSet<_> = config
        .excluded_common_model_keys
        .iter()
        .map(String::as_str)
        .collect();
    let mut seen = BTreeSet::new();
    let prices: Vec<_> = entries
        .into_iter()
        .filter(|entry| {
            selected.contains(entry.key.as_str())
                || (config.include_common_models && entry.common && !excluded.contains(entry.key.as_str()))
        })
        .map(|entry| entry.price)
        .filter(|price| seen.insert(price.model_id.clone()))
        .collect();
    let imported = prices.len();
    let synced_at = chrono::Utc::now().timestamp_millis();
    let changed = update_model_pricing_batch_inner(db, prices, true, Some(synced_at))?;
    Ok(SyncResult { imported, changed })
}
