use crate::{
    Listing,
    imports::net,
    libs::{DefaultValue, UserDefaults},
};
use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::Value;
use std::io::{Cursor, Read};
use url::Url;
use zip::{ZipArchive, result::ZipError};

#[derive(Debug, Deserialize)]
pub struct SourceInfo {
    #[serde(default, alias = "baseURL", alias = "baseUrl")]
    pub url: Option<String>,
    #[serde(default, alias = "contentRating")]
    pub content_rating: Option<u8>,
    pub id: String,
    pub name: String,
    pub version: u32,
    #[serde(default)]
    pub languages: Vec<String>,
    #[serde(skip)]
    pub listings: Vec<Listing>,
}

#[derive(Deserialize)]
struct Manifest {
    info: SourceInfo,
    #[serde(default)]
    listings: Vec<ManifestListing>,
}

#[derive(Deserialize)]
struct ManifestListing {
    id: String,
    name: Option<String>,
    kind: Option<u8>,
}

#[derive(Debug, Deserialize)]
pub struct SourceList {
    pub name: String,
    pub sources: Vec<SourceListEntry>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceListEntry {
    pub id: String,
    pub name: String,
    pub version: u32,
    #[serde(rename = "iconURL")]
    pub icon_url: Option<String>,
    #[serde(rename = "downloadURL")]
    pub download_url: String,
    #[serde(default)]
    pub languages: Vec<String>,
    pub content_rating: Option<u8>,
    #[serde(rename = "baseURL")]
    pub base_url: Option<String>,
    pub min_app_version: Option<String>,
}

impl SourceList {
    pub fn fetch(url: &str) -> Result<Self> {
        let response = net::client(Default::default())?
            .get(url)
            .send()?
            .error_for_status()?;
        let base = response.url().clone();
        let mut list: Self = serde_json::from_slice(&response.bytes()?)?;
        for source in &mut list.sources {
            source.download_url = base.join(&source.download_url)?.into();
            if let Some(icon) = &mut source.icon_url {
                *icon = base.join(icon)?.into();
            }
        }
        Ok(list)
    }
}

impl SourceListEntry {
    pub fn download(&self) -> Result<Vec<u8>> {
        let url = Url::parse(&self.download_url)?;
        Ok(net::client(Default::default())?
            .get(url)
            .send()?
            .error_for_status()?
            .bytes()?
            .into())
    }
}

pub(crate) fn load(bytes: &[u8]) -> Result<(Vec<u8>, SourceInfo, UserDefaults)> {
    let mut zip = ZipArchive::new(Cursor::new(bytes)).context("Opening AIX package")?;
    fn read(zip: &mut ZipArchive<Cursor<&[u8]>>, name: &str, limit: u64) -> Result<Vec<u8>> {
        let file = zip.by_name(name)?;
        ensure!(
            file.size() <= limit,
            "{name} exceeds the package size limit"
        );
        let mut bytes = Vec::new();
        file.take(limit + 1).read_to_end(&mut bytes)?;
        ensure!(
            bytes.len() as u64 <= limit,
            "{name} exceeds the package size limit"
        );
        Ok(bytes)
    }
    let wasm =
        read(&mut zip, "Payload/main.wasm", 32 * 1024 * 1024).context("Reading main.wasm")?;
    let manifest: Manifest =
        serde_json::from_slice(&read(&mut zip, "Payload/source.json", 1024 * 1024)?)
            .context("Reading source.json")?;
    let mut info = manifest.info;
    info.listings = manifest
        .listings
        .into_iter()
        .map(|item| Listing {
            name: item.name.unwrap_or_else(|| item.id.clone()),
            id: item.id,
            kind: if item.kind == Some(1) {
                aidoku::ListingKind::List
            } else {
                aidoku::ListingKind::Default
            },
        })
        .collect();
    let settings = match read(&mut zip, "Payload/settings.json", 1024 * 1024) {
        Err(error)
            if matches!(
                error.downcast_ref::<ZipError>(),
                Some(ZipError::FileNotFound)
            ) =>
        {
            match read(&mut zip, "settings.json", 1024 * 1024) {
                Err(error)
                    if matches!(
                        error.downcast_ref::<ZipError>(),
                        Some(ZipError::FileNotFound)
                    ) =>
                {
                    Value::Null
                }
                result => serde_json::from_slice(&result?).context("Reading settings.json")?,
            }
        }
        result => serde_json::from_slice(&result?).context("Reading settings.json")?,
    };
    let defaults = seed(&settings, &info.languages);
    Ok((wasm, info, defaults))
}

fn seed(settings: &Value, languages: &[String]) -> UserDefaults {
    fn walk(items: &Value, defaults: &mut UserDefaults) {
        let Some(items) = items.as_array() else {
            return;
        };
        for item in items {
            walk(&item["items"], defaults);
            let (Some(key), Some(value)) = (item["key"].as_str(), item.get("default")) else {
                continue;
            };
            let value = match value {
                Value::Bool(value) => DefaultValue::Bool(*value),
                Value::String(value) => DefaultValue::String(value.clone()),
                Value::Array(_) => match serde_json::from_value(value.clone()) {
                    Ok(values) => DefaultValue::StringArray(values),
                    Err(_) => continue,
                },
                Value::Number(value) => {
                    if let Some(value) = value.as_i64().and_then(|v| i32::try_from(v).ok()) {
                        DefaultValue::Int(value)
                    } else if let Some(value) = value.as_f64() {
                        DefaultValue::Float(value as f32)
                    } else {
                        continue;
                    }
                }
                Value::Null => DefaultValue::Null,
                Value::Object(_) => continue,
            };
            defaults.set(key.to_owned(), value);
        }
    }

    let mut defaults = UserDefaults::new();
    walk(settings, &mut defaults);
    let preferred = languages
        .iter()
        .find(|lang| *lang == "en")
        .or_else(|| languages.first());
    defaults.set(
        "languages".into(),
        DefaultValue::StringArray(preferred.cloned().into_iter().collect()),
    );
    defaults
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seeds_nested_defaults_and_preferred_language() {
        let settings = serde_json::json!([{ "type":"group", "items":[
            {"type":"switch","key":"enabled","default":true},
            {"type":"select","key":"region","default":"us"},
            {"type":"multi-select","key":"tags","default":["a","b"]}
        ]}]);
        let defaults = seed(&settings, &["ja".into(), "en".into()]);
        assert!(matches!(
            defaults.get("enabled"),
            Some(DefaultValue::Bool(true))
        ));
        assert!(matches!(defaults.get("region"), Some(DefaultValue::String(s)) if s == "us"));
        assert!(
            matches!(defaults.get("tags"), Some(DefaultValue::StringArray(s)) if s == &["a", "b"])
        );
        assert!(
            matches!(defaults.get("languages"), Some(DefaultValue::StringArray(s)) if s == &["en"])
        );
    }
}
