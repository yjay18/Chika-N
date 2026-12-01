// Login and notification ABI adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use crate::{
    Source,
    libs::{DefaultValue, UserDefaults},
    package::default_value,
};
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::collections::BTreeMap;

pub(crate) fn find<'a>(items: &'a Value, key: &str) -> Option<&'a Value> {
    items.as_array()?.iter().find_map(|item| {
        if item["key"].as_str() == Some(key) {
            Some(item)
        } else {
            find(&item["items"], key)
        }
    })
}

pub(crate) fn apply(
    defaults: &mut UserDefaults,
    item: &Value,
    key: &str,
    value: Value,
) -> Result<()> {
    if item["type"] == "login" {
        match item["method"].as_str() {
            Some("web") => {
                let cookies: Option<BTreeMap<String, String>> =
                    serde_json::from_value(value.clone())?;
                let (keys, values) = match cookies {
                    Some(cookies) => {
                        let (keys, values) = cookies.into_iter().unzip();
                        (
                            DefaultValue::StringArray(keys),
                            DefaultValue::StringArray(values),
                        )
                    }
                    None => (DefaultValue::Null, DefaultValue::Null),
                };
                defaults.set(format!("{key}.keys"), keys);
                defaults.set(format!("{key}.values"), values);
            }
            Some("basic") => {
                let session: Option<BTreeMap<String, String>> =
                    serde_json::from_value(value.clone())?;
                for field in ["username", "cookie", "password"] {
                    let stored = session
                        .as_ref()
                        .and_then(|s| s.get(field))
                        .filter(|_| field != "password")
                        .map_or(DefaultValue::Null, |v| DefaultValue::String(v.clone()));
                    defaults.set(format!("{key}.{field}"), stored);
                }
            }
            _ => return Ok(()),
        }
        // Keep only a login indicator at the root key. Credentials stay out of settings responses.
        defaults.set(
            key.into(),
            if value.is_null() {
                DefaultValue::Null
            } else {
                DefaultValue::Bool(true)
            },
        );
    } else {
        let value = if item["type"] == "stepper"
            && matches!(defaults.get(key), Some(DefaultValue::Float(_)))
        {
            DefaultValue::Float(value.as_f64().context("Expected a number")? as f32)
        } else {
            default_value(value)?
        };
        defaults.set(key.into(), value);
    }
    Ok(())
}

impl Source {
    pub fn settings(&self) -> Value {
        fn annotate(items: &mut Value, defaults: &UserDefaults) {
            let Some(items) = items.as_array_mut() else {
                return;
            };
            for item in items {
                if let Some(children) = item.get_mut("items") {
                    annotate(children, defaults);
                }
                if let Some(key) = item["key"].as_str() {
                    item["value"] = match defaults.get(key) {
                        Some(DefaultValue::Bool(value)) => json!(value),
                        Some(DefaultValue::Int(value)) => json!(value),
                        Some(DefaultValue::Float(value)) => json!(value),
                        Some(DefaultValue::String(value)) => json!(value),
                        Some(DefaultValue::StringArray(value)) => json!(value),
                        _ => Value::Null,
                    };
                }
            }
        }
        let mut settings = self.settings.clone();
        if !settings.is_array() {
            return json!([]);
        }
        annotate(&mut settings, &self.store.data().defaults);
        settings
    }

    pub fn set_setting(&mut self, key: &str, value: Value) -> Result<()> {
        let item = find(&self.settings, key).context("Unknown setting")?;
        let notification = item["notification"].as_str().map(str::to_owned);
        let previous = self.store.data().defaults.clone();
        apply(&mut self.store.data_mut().defaults, item, key, value)?;
        if let Some(notification) = notification {
            if let Err(error) = self.notify_setting(&notification) {
                self.store.data_mut().defaults = previous;
                return Err(error);
            }
        }
        Ok(())
    }

    pub fn notify_setting(&mut self, notification: &str) -> Result<()> {
        if !self.has("handle_notification") {
            return Ok(());
        }
        let function = self
            .instance
            .get_typed_func::<i32, i32>(&self.store, "handle_notification")?;
        let arg = self.arg(&notification)?;
        let result = function.call(&mut self.store, arg);
        self.store.data_mut().store.remove(arg);
        ensure!(result? == 0, "Add-on notification failed");
        Ok(())
    }

    fn require_login(&self, key: &str, method: &str) -> Result<()> {
        let item = find(&self.settings, key).context("Unknown login setting")?;
        ensure!(
            item["type"] == "login" && item["method"] == method,
            "Incompatible login setting"
        );
        Ok(())
    }

    pub fn web_login(&mut self, key: &str, cookies: BTreeMap<String, String>) -> Result<bool> {
        self.require_login(key, "web")?;
        let (keys, values): (Vec<_>, Vec<_>) = cookies.iter().unzip();
        let k = self.arg(&key)?;
        let names = self.arg(&keys)?;
        let contents = self.arg(&values)?;
        let accepted: bool = self.call(
            "handle_web_login",
            (k, names, contents),
            &[k, names, contents],
        )?;
        if accepted {
            self.set_setting(key, json!(cookies))?;
        }
        Ok(accepted)
    }

    pub fn basic_login(&mut self, key: &str, username: &str, password: &str) -> Result<Value> {
        self.require_login(key, "basic")?;
        let k = self.arg(&key)?;
        let user = self.arg(&username)?;
        let pass = self.arg(&password)?;
        let previous = self.store.data().defaults.clone();
        let accepted = self.call("handle_basic_login", (k, user, pass), &[k, user, pass]);
        if !matches!(accepted, Ok(true)) {
            self.store.data_mut().defaults = previous;
            return accepted.map(|_: bool| Value::Null);
        }
        // Gigaviewer writes the session cookie during authentication.
        let mut session = json!({"username": username});
        if let Some(DefaultValue::String(cookie)) =
            self.store.data().defaults.get(&format!("{key}.cookie"))
        {
            session["cookie"] = json!(cookie);
        }
        if let Err(error) = self.set_setting(key, session.clone()) {
            self.store.data_mut().defaults = previous;
            return Err(error);
        }
        Ok(session)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn fixture(name: &str) -> Vec<u8> {
        std::fs::read(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("testdata/all")
                .join(name),
        )
        .unwrap()
    }

    #[test]
    fn mangadex_settings_expose_and_restore_overrides() {
        let bytes = fixture("multi.mangadex-v15.aix");
        let mut source = Source::load(&bytes).unwrap();
        assert_eq!(
            find(&source.settings(), "dataSaver").unwrap()["value"],
            false
        );
        source.set_setting("dataSaver", json!(true)).unwrap();
        assert_eq!(
            find(&source.settings(), "dataSaver").unwrap()["value"],
            true
        );
        assert!(matches!(
            source.store.data().defaults.get("dataSaver"),
            Some(DefaultValue::Bool(true))
        ));
        let restored = Source::load_with_settings(
            &bytes,
            [("dataSaver".into(), json!(true))].into_iter().collect(),
        )
        .unwrap();
        assert_eq!(
            find(&restored.settings(), "dataSaver").unwrap()["value"],
            true
        );
    }

    #[test]
    fn batcave_persists_only_accepted_cookies_in_map_defaults() {
        let bytes = fixture("en.batcave-v3.aix");
        let mut source = Source::load(&bytes).unwrap();
        assert!(!source.web_login("verify", BTreeMap::new()).unwrap());
        assert!(source.store.data().defaults.get("verify.keys").is_none());
        let cookies = BTreeMap::from([("__guard_trust".into(), "fixture-cookie".into())]);
        assert!(source.web_login("verify", cookies.clone()).unwrap());
        let restored = Source::load_with_settings(
            &bytes,
            [("verify".into(), json!(cookies))].into_iter().collect(),
        )
        .unwrap();
        for player in [&source, &restored] {
            let defaults = &player.store.data().defaults;
            let (Some(DefaultValue::StringArray(names)), Some(DefaultValue::StringArray(values))) =
                (defaults.get("verify.keys"), defaults.get("verify.values"))
            else {
                panic!("Missing cookie map")
            };
            assert_eq!(
                names
                    .iter()
                    .cloned()
                    .zip(values.iter().cloned())
                    .collect::<BTreeMap<_, _>>(),
                cookies
            );
            assert_eq!(find(&player.settings(), "verify").unwrap()["value"], true);
        }
        source.set_setting("verify", Value::Null).unwrap();
        assert!(matches!(
            source.store.data().defaults.get("verify.keys"),
            Some(DefaultValue::Null)
        ));
    }
}
