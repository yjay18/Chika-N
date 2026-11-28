use crate::store::{normalize, similarity};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashSet, VecDeque},
    fs::{self, OpenOptions},
    io::{self, Write},
    path::Path,
    sync::{
        Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

#[derive(Default, Deserialize, Serialize)]
pub(crate) struct Cache {
    version: u32,
    #[serde(default)]
    retry_after: Option<u64>,
    entries: BTreeMap<String, Entry>,
}

#[derive(Deserialize, Serialize)]
struct Entry {
    at: u64,
    media: Option<Value>,
}

pub(crate) fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

impl Cache {
    pub(crate) fn read(path: &Path) -> Result<Self> {
        match fs::read(path) {
            Ok(bytes) => {
                let cache: Self = serde_json::from_slice(&bytes)?;
                anyhow::ensure!(cache.version == 1, "Unsupported AniList cache version");
                Ok(cache)
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Self {
                version: 1,
                ..Self::default()
            }),
            Err(error) => Err(error.into()),
        }
    }

    pub(crate) fn get(&self, key: &str, timestamp: u64) -> Option<&Option<Value>> {
        self.entries
            .get(key)
            .filter(|entry| {
                let days = if entry.media.is_some() { 30 } else { 7 };
                timestamp.saturating_sub(entry.at) < days * 86400
            })
            .map(|entry| &entry.media)
    }

    fn write(&mut self, path: &Path) -> Result<()> {
        if self.entries.len() > 5000 {
            let mut newest: Vec<_> = self
                .entries
                .iter()
                .map(|(key, entry)| (entry.at, key.clone()))
                .collect();
            newest.sort_unstable();
            for (_, key) in newest.into_iter().take(self.entries.len() - 5000) {
                self.entries.remove(&key);
            }
        }
        static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);
        let (temp, mut file) = loop {
            let suffix = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
            let mut temp = path.as_os_str().to_owned();
            temp.push(format!(".{}.{suffix}.tmp", std::process::id()));
            match OpenOptions::new().write(true).create_new(true).open(&temp) {
                Ok(file) => break (temp, file),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(error.into()),
            }
        };
        let result = (|| -> Result<()> {
            serde_json::to_writer(&mut file, self)?;
            file.flush()?;
            file.sync_all()?;
            fs::rename(&temp, path)?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(temp);
        }
        result
    }
}

pub(crate) fn names(media: &Value) -> impl Iterator<Item = &str> {
    ["english", "romaji", "native"]
        .into_iter()
        .filter_map(|key| media["title"][key].as_str())
        .chain(
            media["synonyms"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str),
        )
        .filter(|name| !name.trim().is_empty())
}

fn choose(title: &str, candidates: &[Value]) -> Option<Value> {
    candidates
        .iter()
        .filter(|media| media["format"] != "NOVEL" && media["id"].is_u64())
        .filter_map(|media| {
            let score = names(media)
                .flat_map(|name| {
                    let prefix = name
                        .split([':'])
                        .flat_map(|part| part.split(" - "))
                        .flat_map(|part| part.split(" – "))
                        .next()
                        .unwrap_or("")
                        .trim();
                    [
                        Some(name),
                        (prefix.chars().count() >= 3 && prefix != name).then_some(prefix),
                    ]
                    .into_iter()
                    .flatten()
                })
                .map(|name| similarity(title, &normalize(name)))
                .fold(0.0, f64::max);
            (score >= 0.9).then_some((score, media["popularity"].as_u64().unwrap_or(0), media))
        })
        .max_by(|a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)))
        .map(|(_, _, media)| media.clone())
}

fn query(titles: &[(&str, &str)]) -> Value {
    let mut variables = serde_json::Map::new();
    let mut parameters = Vec::new();
    let mut pages = String::new();
    for (index, (_, title)) in titles.iter().enumerate() {
        parameters.push(format!("$s{index}: String!"));
        variables.insert(format!("s{index}"), json!(title));
        pages.push_str(&format!("q{index}: Page(perPage: 6) {{ media(search: $s{index}, type: MANGA, sort: SEARCH_MATCH) {{ ...Fields }} }}\n"));
    }
    json!({
        "query": format!("query({}) {{ {pages} }} fragment Fields on Media {{ id format status chapters averageScore popularity isAdult countryOfOrigin genres synonyms title {{ romaji english native }} coverImage {{ extraLarge color }} description(asHtml: false) startDate {{ year }} }}", parameters.join(", ")),
        "variables": variables
    })
}

#[derive(Default)]
struct Limiter(VecDeque<Instant>);

impl Limiter {
    fn spacing_delay(&self, now: Instant) -> Duration {
        self.0.back().map_or(Duration::ZERO, |sent| {
            Duration::from_millis(2500).saturating_sub(now.duration_since(*sent))
        })
    }

    fn take(&mut self, now: Instant) -> bool {
        while self
            .0
            .front()
            .is_some_and(|sent| now.duration_since(*sent).as_secs() >= 60)
        {
            self.0.pop_front();
        }
        if self.0.len() >= 20 {
            return false;
        }
        self.0.push_back(now);
        true
    }
}

enum Response {
    Json(Value),
    Throttled(u64),
}

fn answers(response: &Value, batch: &[(&str, &str)]) -> Option<Vec<Option<Value>>> {
    if response.get("errors").is_some_and(|errors| {
        !errors.is_null() && errors.as_array().is_none_or(|items| !items.is_empty())
    }) {
        return None;
    }
    batch
        .iter()
        .enumerate()
        .map(|(index, (key, _))| {
            response["data"][format!("q{index}")]["media"]
                .as_array()
                .map(|media| choose(key, media))
        })
        .collect()
}

fn lookup_with(
    path: &Path,
    titles: &[String],
    clock: impl Fn() -> (u64, Instant),
    limiter: &mut Limiter,
    sleep: impl Fn(Duration),
    send: impl Fn(Value) -> Result<Response>,
) -> Result<Value> {
    let mut cache = Cache::read(path)?;
    let (timestamp, _) = clock();
    let mut pending = Vec::new();
    let mut found = BTreeMap::new();
    let mut seen = HashSet::new();
    for title in titles {
        let key = normalize(title);
        if let Some(media) = cache.get(&key, timestamp) {
            found.insert(key, media.clone());
        } else if seen.insert(key.clone()) {
            pending.push((key, title.as_str()));
        }
    }
    let mut queue: VecDeque<_> = pending
        .chunks(5)
        .map(|chunk| {
            chunk
                .iter()
                .map(|(key, title)| (key.as_str(), *title))
                .collect::<Vec<_>>()
        })
        .collect();
    let mut changed = false;
    while let Some(batch) = queue.pop_front() {
        let (timestamp, instant) = clock();
        if cache.retry_after.is_some_and(|until| until > timestamp) {
            break;
        }
        let body = query(&batch);
        let mut delay = limiter.spacing_delay(instant);
        while !delay.is_zero() {
            sleep(delay);
            delay = limiter.spacing_delay(clock().1);
        }
        if !limiter.take(clock().1) {
            break;
        }
        match send(body) {
            Err(_) => break,
            Ok(Response::Throttled(seconds)) => {
                cache.retry_after = Some(clock().0.saturating_add(seconds));
                changed = true;
                break;
            }
            Ok(Response::Json(response)) => match answers(&response, &batch) {
                Some(results) => {
                    for ((key, _), media) in batch.into_iter().zip(results) {
                        cache.entries.insert(
                            key.into(),
                            Entry {
                                at: clock().0,
                                media: media.clone(),
                            },
                        );
                        found.insert(key.into(), media);
                    }
                    cache.retry_after = None;
                    changed = true;
                }
                None if batch.len() > 1 => {
                    for title in batch.into_iter().rev() {
                        queue.push_front(vec![title]);
                    }
                }
                None => {}
            },
        }
    }
    if changed {
        cache.write(path)?;
    }
    let remaining: Vec<_> = titles
        .iter()
        .filter(|title| !found.contains_key(&normalize(title)))
        .collect();
    Ok(json!({"found": found, "remaining": remaining}))
}

pub fn lookup(path: &Path, titles: &[String]) -> Result<Value> {
    static LIMITER: Mutex<Limiter> = Mutex::new(Limiter(VecDeque::new()));
    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(20))
        .user_agent("Chika-N")
        .redirect(reqwest::redirect::Policy::none())
        .build()?;
    let mut limiter = LIMITER
        .lock()
        .map_err(|_| anyhow::anyhow!("AniList lock poisoned"))?;
    lookup_with(
        path,
        titles,
        || (now(), Instant::now()),
        &mut limiter,
        std::thread::sleep,
        |body| {
            let response = client
                .post("https://graphql.anilist.co")
                .header("Content-Type", "application/json")
                .body(serde_json::to_vec(&body)?)
                .send()?;
            if response.status().as_u16() == 429 {
                let retry = response
                    .headers()
                    .get("Retry-After")
                    .and_then(|value| value.to_str().ok())
                    .and_then(|value| {
                        value.parse().ok().or_else(|| {
                            chrono::DateTime::parse_from_rfc2822(value)
                                .ok()
                                .map(|date| (date.timestamp().max(0) as u64).saturating_sub(now()))
                        })
                    })
                    .unwrap_or(60);
                return Ok(Response::Throttled(retry));
            }
            let status = response.status();
            let value: Value = serde_json::from_slice(&response.bytes()?)?;
            anyhow::ensure!(
                status.is_success() || value.get("errors").is_some(),
                "AniList HTTP {status}"
            );
            Ok(Response::Json(value))
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_candidates_and_uses_name_score_then_popularity() {
        let response = json!({"data":{"q0":{"media":[
            {"id":1,"format":"NOVEL","title":{"english":"Demon Slayer"},"popularity":999},
            {"id":2,"title":{"english":"Demon Slayer: Kimetsu no Yaiba"},"popularity":100},
            {"id":3,"synonyms":["Demon Slayex"],"popularity":300},
            {"id":4,"title":{"romaji":"Demon Slayer – Side Story"},"popularity":200}
        ]},"q1":{"media":[{"id":5,"title":{"english":"abcdefghYY"}}]}}});
        let results = answers(
            &response,
            &[
                ("demon slayer", "Demon Slayer"),
                ("abcdefghij", "abcdefghij"),
            ],
        )
        .unwrap();
        assert_eq!(results[0].as_ref().unwrap()["id"], 4);
        assert!(results[1].is_none());
        assert!(answers(&json!({"errors":[{"message":"failed"}]}), &[("a", "A")]).is_none());
    }

    #[test]
    fn query_batches_five_aliases_and_uses_variables() {
        let batch = [("a", "A"), ("b", "B"), ("c", "C"), ("d", "D"), ("e", "E")];
        let body = query(&batch);
        let graphql = body["query"].as_str().unwrap();
        for (i, (_, title)) in batch.iter().enumerate() {
            assert!(graphql.contains(&format!("q{i}: Page(perPage: 6) {{ media(search: $s{i}")));
            assert_eq!(body["variables"][format!("s{i}")], *title);
        }
        assert!(!graphql.contains("q5"));
    }

    #[test]
    fn limiter_uses_a_sliding_sixty_second_window() {
        let now = Instant::now();
        let mut limiter = Limiter::default();
        for second in 0..20 {
            assert!(limiter.take(now + std::time::Duration::from_secs(second)));
        }
        assert!(!limiter.take(now + std::time::Duration::from_secs(59)));
        let boundary = now + std::time::Duration::from_secs(60);
        assert!(limiter.take(boundary));
        assert!(!limiter.take(boundary));
    }

    #[test]
    fn cache_prunes_and_atomically_replaces_file() {
        let directory =
            std::env::temp_dir().join(format!("chika-cache-test-{}", std::process::id()));
        fs::create_dir(&directory).unwrap();
        let path = directory.join("cache.json");
        let mut cache = Cache::read(&path).unwrap();
        for at in 0..5002 {
            cache
                .entries
                .insert(at.to_string(), Entry { at, media: None });
        }
        cache.entries.get_mut("5001").unwrap().media = Some(json!({"id":1}));
        fs::write(&path, b"old").unwrap();
        let old = fs::File::open(&path).unwrap();
        cache.write(&path).unwrap();
        let mut old_text = String::new();
        std::io::Read::read_to_string(&mut &old, &mut old_text).unwrap();
        assert_eq!(old_text, "old");
        assert_eq!(fs::read_dir(&directory).unwrap().count(), 1);
        let cache = Cache::read(&path).unwrap();
        assert_eq!(cache.entries.len(), 5000);
        assert!(!cache.entries.contains_key("0"));
        assert!(!cache.entries.contains_key("1"));
        assert!(cache.get("5000", 5000 + 7 * 86400 - 1).is_some());
        assert!(cache.get("5000", 5000 + 7 * 86400).is_none());
        assert!(cache.get("5001", 5001 + 30 * 86400 - 1).is_some());
        assert!(cache.get("5001", 5001 + 30 * 86400).is_none());
        fs::remove_file(path).unwrap();
        fs::remove_dir(directory).unwrap();
    }

    #[test]
    fn failed_batch_retries_individually_and_429_defers_remaining() {
        use std::cell::Cell;
        let path =
            std::env::temp_dir().join(format!("chika-lookup-test-{}.json", std::process::id()));
        let calls = Cell::new(0);
        let timestamp = 1000;
        let instant = Instant::now();
        let elapsed = Cell::new(Duration::ZERO);
        let clock = || (timestamp, instant + elapsed.get());
        let sleep = |delay| elapsed.set(elapsed.get() + delay);
        let mut limiter = Limiter::default();
        let titles = ["First".to_string(), "Second".to_string()];
        let result = lookup_with(&path, &titles, clock, &mut limiter, sleep, |body| {
            let call = calls.get();
            calls.set(call + 1);
            assert_eq!(elapsed.get(), Duration::from_millis(2500 * call));
            Ok(match call {
                0 => {
                    assert_eq!(body["variables"]["s1"], "Second");
                    Response::Json(json!({"errors":[{"message":"retry"}]}))
                }
                1 => {
                    assert_eq!(body["variables"]["s0"], "First");
                    Response::Json(json!({"data":{"q0":{"media":[]}}}))
                }
                2 => {
                    assert_eq!(body["variables"]["s0"], "Second");
                    Response::Throttled(45)
                }
                _ => panic!("unexpected request"),
            })
        })
        .unwrap();
        assert_eq!(
            result,
            json!({"found":{"first":null},"remaining":["Second"]})
        );
        assert_eq!(Cache::read(&path).unwrap().retry_after, Some(1045));
        let cached = lookup_with(&path, &titles, clock, &mut limiter, sleep, |_| {
            panic!("sent during cooldown")
        })
        .unwrap();
        assert_eq!(cached, result);
        fs::remove_file(path).unwrap();
    }
}
