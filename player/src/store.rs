use crate::anilist::{self, Cache};
use anyhow::{Result, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
};

pub fn normalize(title: &str) -> String {
    let mut unbracketed = String::new();
    let mut open = Vec::new();
    for (index, ch) in title.char_indices() {
        match ch {
            '(' | '[' | '{' | '【' => open.push((ch, index)),
            ')' | ']' | '}' | '】'
                if open.last().is_some_and(|(start, _)| {
                    matches!(
                        (*start, ch),
                        ('(', ')') | ('[', ']') | ('{', '}') | ('【', '】')
                    )
                }) =>
            {
                open.pop();
            }
            _ if open.is_empty() => unbracketed.push(ch),
            _ => {}
        }
    }
    if let Some((_, first)) = open.first() {
        unbracketed.push_str(&title[*first..]);
    }
    fn fold(input: &str) -> String {
        let mut text = String::new();
        for ch in input.chars().flat_map(char::to_lowercase) {
            let replacement = match ch {
                'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'ā' | 'ă' | 'ą' | 'ǎ' | 'ǻ' | 'ạ' | 'ả'
                | 'ấ' | 'ầ' | 'ẩ' | 'ẫ' | 'ậ' | 'ắ' | 'ằ' | 'ẳ' | 'ẵ' | 'ặ' => {
                    "a"
                }
                'ç' | 'ć' | 'ĉ' | 'ċ' | 'č' => "c",
                'ď' | 'đ' | 'ð' => "d",
                'è' | 'é' | 'ê' | 'ë' | 'ē' | 'ĕ' | 'ė' | 'ę' | 'ě' | 'ẹ' | 'ẻ' | 'ẽ' | 'ế'
                | 'ề' | 'ể' | 'ễ' | 'ệ' => "e",
                'ĝ' | 'ğ' | 'ġ' | 'ģ' => "g",
                'ĥ' | 'ħ' => "h",
                'ì' | 'í' | 'î' | 'ï' | 'ĩ' | 'ī' | 'ĭ' | 'į' | 'ı' | 'ǐ' | 'ỉ' | 'ị' => {
                    "i"
                }
                'ĵ' => "j",
                'ķ' => "k",
                'ĺ' | 'ļ' | 'ľ' | 'ŀ' | 'ł' => "l",
                'ñ' | 'ń' | 'ņ' | 'ň' => "n",
                'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' | 'ō' | 'ŏ' | 'ő' | 'ǒ' | 'ǿ' | 'ọ' | 'ỏ'
                | 'ố' | 'ồ' | 'ổ' | 'ỗ' | 'ộ' | 'ơ' | 'ớ' | 'ờ' | 'ở' | 'ỡ' | 'ợ' => {
                    "o"
                }
                'ŕ' | 'ŗ' | 'ř' => "r",
                'ś' | 'ŝ' | 'ş' | 'š' | 'ș' => "s",
                'ţ' | 'ť' | 'ŧ' | 'ț' => "t",
                'ù' | 'ú' | 'û' | 'ü' | 'ũ' | 'ū' | 'ŭ' | 'ů' | 'ű' | 'ų' | 'ǔ' | 'ụ' | 'ủ'
                | 'ư' | 'ứ' | 'ừ' | 'ử' | 'ữ' | 'ự' => "u",
                'ŵ' => "w",
                'ý' | 'ÿ' | 'ŷ' | 'ỳ' | 'ỵ' | 'ỷ' | 'ỹ' => "y",
                'ź' | 'ż' | 'ž' => "z",
                'ß' => "ss",
                'æ' | 'ǽ' => "ae",
                'œ' => "oe",
                'þ' => "th",
                '&' => " and ",
                '\'' | '"' | '’' | '‘' | '“' | '”' | 'ʼ' | '＇' | '＂' | '«' | '»' | '„' | '‟' => {
                    ""
                }
                '\u{0300}'..='\u{036f}' => "",
                _ if ch.is_alphabetic() || ch.is_numeric() => {
                    text.push(ch);
                    continue;
                }
                _ => " ",
            };
            text.push_str(replacement);
        }
        text.split_whitespace().collect::<Vec<_>>().join(" ")
    }
    let stripped = fold(&unbracketed);
    let folded = if stripped.is_empty() {
        fold(title)
    } else {
        stripped
    };
    folded.strip_prefix("the ").unwrap_or(&folded).to_owned()
}

pub(crate) fn similarity(a: &str, b: &str) -> f64 {
    if a == b {
        return 1.0;
    }
    let right: Vec<_> = b.chars().collect();
    let mut distances: Vec<_> = (0..=right.len()).collect();
    let mut left_len = 0;
    for (i, left) in a.chars().enumerate() {
        left_len = i + 1;
        let mut diagonal = distances[0];
        distances[0] = left_len;
        for (j, &right) in right.iter().enumerate() {
            let above = distances[j + 1];
            distances[j + 1] = (above + 1)
                .min(distances[j] + 1)
                .min(diagonal + usize::from(left != right));
            diagonal = above;
        }
    }
    1.0 - distances[right.len()] as f64 / left_len.max(right.len()) as f64
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Class {
    Skip,
    Latest,
    New,
    Popular,
    Featured,
    Other,
}

fn classify(title: &str, fallback: Class) -> Class {
    let lower = title.to_lowercase();
    let words: Vec<_> = lower
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .collect();
    let has = |terms: &[&str]| terms.iter().any(|term| words.contains(term));
    if has(&["novel", "novels"]) {
        Class::Skip
    } else if has(&["latest", "update", "updates", "updated"])
        || words
            .windows(2)
            .any(|pair| matches!(pair, ["new", "chapter" | "release"]))
    {
        Class::Latest
    } else if has(&[
        "new", "added", "arrival", "arrivals", "season", "seasonal", "fresh",
    ]) {
        Class::New
    } else if lower.contains("ランキング")
        || has(&[
            "popular", "trending", "trend", "top", "most", "rank", "ranking", "best", "hot",
            "rising", "weekly", "monthly",
        ])
    {
        Class::Popular
    } else if has(&[
        "featured",
        "pick",
        "picks",
        "recommend",
        "recommended",
        "recommendations",
        "spotlight",
        "gem",
        "gems",
        "editor",
        "staff",
        "binge",
    ]) {
        Class::Featured
    } else {
        fallback
    }
}

#[derive(Deserialize)]
struct Input {
    mode: String,
    allow_adult: bool,
    anilist_cache: Option<PathBuf>,
    genre: Option<String>,
    sites: Vec<Site>,
}

#[derive(Deserialize)]
struct Site {
    id: String,
    name: String,
    adult: bool,
    home: Option<Home>,
    #[serde(default)]
    lists: Vec<List>,
}

#[derive(Deserialize)]
struct Home {
    components: Vec<Component>,
}

#[derive(Deserialize)]
struct Component {
    title: Option<String>,
    value: Value,
}

#[derive(Deserialize)]
struct List {
    title: String,
    entries: Vec<Value>,
    listing: Option<Value>,
}

#[derive(Default)]
struct Entry<'a> {
    manga: &'a Value,
    image: Option<&'a str>,
    subtitle: Option<String>,
    chapter: Option<&'a Value>,
}

struct Row<'a> {
    title: &'a str,
    listing: Option<&'a Value>,
    class: Class,
    featured: bool,
    entries: Vec<Entry<'a>>,
}

impl Component {
    fn row(&self) -> Option<Row<'_>> {
        let (kind, value) = self.value.as_object()?.iter().next()?;
        let fallback = match kind.as_str() {
            "Filters" | "Links" => return None,
            "MangaList" if value["ranking"] == true => Class::Popular,
            "MangaChapterList" => Class::Latest,
            _ => Class::Other,
        };
        let class = classify(self.title.as_deref().unwrap_or_default(), fallback);
        let entries = value[if kind == "ImageScroller" {
            "links"
        } else {
            "entries"
        }]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|item| match kind.as_str() {
            "BigScroller" => Some(Entry {
                manga: item,
                ..Entry::default()
            }),
            "MangaChapterList" => Some(Entry {
                manga: item.get("manga")?,
                subtitle: item["chapter"]["chapter_number"]
                    .as_f64()
                    .map(|number| format!("Ch. {}", number as f32)),
                chapter: item.get("chapter"),
                ..Entry::default()
            }),
            _ => Some(Entry {
                manga: item["value"].get("Manga")?,
                image: item["image_url"].as_str(),
                subtitle: item["subtitle"].as_str().map(str::to_owned),
                ..Entry::default()
            }),
        })
        .collect();
        Some(Row {
            title: self.title.as_deref().unwrap_or_default(),
            listing: match kind.as_str() {
                "Scroller" | "MangaList" | "MangaChapterList" => {
                    value.get("listing").filter(|listing| listing.is_object())
                }
                _ => None,
            },
            class,
            featured: matches!(kind.as_str(), "ImageScroller" | "BigScroller"),
            entries,
        })
    }
}

struct Series {
    card: Value,
    site_ids: HashSet<String>,
    adult_sites_only: bool,
    explicit_adult: bool,
    popular_score: f64,
    best_position: usize,
    lookup: Option<String>,
    site_description: Option<String>,
    anilist_description: bool,
}

fn plain_description(html: &str) -> String {
    let fragment = scraper::Html::parse_fragment(html);
    let mut plain = String::new();
    for node in fragment.tree.root().descendants() {
        match node.value() {
            scraper::Node::Text(text) => plain.push_str(text),
            scraper::Node::Element(element) if element.name() == "br" => plain.push('\n'),
            _ => {}
        }
    }
    // AniList puts newlines next to its <br>s: keep paragraphs, drop the gaps between them.
    let mut text = String::new();
    let mut gap = false;
    for line in plain.lines().map(str::trim) {
        if line.is_empty() {
            gap = !text.is_empty();
            continue;
        }
        if !text.is_empty() {
            text.push_str(if gap { "\n\n" } else { "\n" });
        }
        text.push_str(line);
        gap = false;
    }
    text
}

impl Series {
    fn new(
        id: &str,
        title: &str,
        site: &Site,
        entry: &Entry<'_>,
        cached: Option<&Option<Value>>,
    ) -> Self {
        let media = cached.and_then(Option::as_ref).unwrap_or(&Value::Null);
        let names: Vec<_> = anilist::names(media).collect();
        let cover = media["coverImage"]["extraLarge"]
            .as_str()
            .map(|url| json!({"url":url,"site":null}))
            .or_else(|| {
                entry.manga["cover"]
                    .as_str()
                    .or(entry.image)
                    .map(|url| json!({"url":url,"site":site.id}))
            });
        let description = media["description"].as_str().map(plain_description);
        let genres = media["genres"].as_array().cloned().unwrap_or_else(|| {
            entry.manga["tags"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .filter(|tag| !tag.trim().is_empty())
                .take(8)
                .map(|tag| {
                    let name = tag.to_lowercase();
                    let words: Vec<String> = name
                        .split_whitespace()
                        .map(|word| {
                            let mut chars = word.chars();
                            let initial: String = chars.next().unwrap().to_uppercase().collect();
                            initial + chars.as_str()
                        })
                        .collect();
                    json!(words.join(" "))
                })
                .collect()
        });
        let status = match media["status"].as_str() {
            Some("RELEASING") => "Ongoing",
            Some("FINISHED") => "Completed",
            Some("HIATUS") => "Hiatus",
            Some("CANCELLED") => "Cancelled",
            Some("NOT_YET_RELEASED") => "Upcoming",
            _ => entry.manga["status"].as_str().unwrap_or("Unknown"),
        };
        Self {
            card: json!({
                // The site's own title beats romaji: English-language sites give the English one.
                "id":id, "title": media["title"]["english"].as_str().filter(|title| !title.trim().is_empty())
                    .or(Some(title).filter(|title| !title.trim().is_empty()))
                    .or_else(|| media["title"]["romaji"].as_str()).unwrap_or(title),
                "names":names, "cover":cover, "description":description, "genres":genres, "status":status,
                "score":media["averageScore"], "popularity":media["popularity"], "year":media["startDate"]["year"],
                "anilist_id":media["id"], "adult":false, "subtitle":entry.subtitle, "sources":[]
            }),
            site_ids: HashSet::new(),
            adult_sites_only: true,
            explicit_adult: media["isAdult"] == true,
            popular_score: 0.0,
            best_position: usize::MAX,
            lookup: cached.is_none().then(|| title.to_owned()),
            site_description: None,
            anilist_description: description.is_some(),
        }
    }

    fn add(&mut self, site: &Site, entry: &Entry<'_>, title: &str, position: usize) -> Result<()> {
        let names = self.card["names"].as_array_mut().unwrap();
        if !names.iter().any(|name| name == title) {
            names.push(json!(title));
        }
        self.explicit_adult |= entry.manga["content_rating"] == "NSFW";
        self.adult_sites_only &= site.adult;
        self.best_position = self.best_position.min(position);
        if !self.anilist_description
            && let Some(description) = entry.manga["description"].as_str()
            && self
                .site_description
                .as_ref()
                .is_none_or(|old| description.chars().count() > old.chars().count())
        {
            self.site_description = Some(description.to_owned());
        }
        if self.site_ids.insert(site.id.clone()) {
            self.card["sources"].as_array_mut().unwrap().push(json!({
                "site":site.id, "site_name":site.name, "manga_json":serde_json::to_string(entry.manga)?,
                "chapter_json":entry.chapter.map(serde_json::to_string).transpose()?, "subtitle":entry.subtitle,
            }));
        }
        Ok(())
    }
}

type RowItems = Vec<(usize, Option<String>)>;

fn round_robin(rows: &[RowItems], allowed: &[bool], limit: usize) -> RowItems {
    let mut seen = HashSet::new();
    let depth = rows.iter().map(Vec::len).max().unwrap_or_default();
    (0..depth)
        .flat_map(|position| rows.iter().filter_map(move |row| row.get(position)))
        .filter(|(id, _)| allowed[*id] && seen.insert(*id))
        .take(limit)
        .cloned()
        .collect()
}

pub fn build(input: &str) -> Result<Value> {
    let input: Input = serde_json::from_str(input)?;
    let search = input.mode == "search";
    let site_mode = input.mode == "site";
    ensure!(
        search || site_mode || input.mode == "home",
        "Invalid store mode"
    );
    let cache = input
        .anilist_cache
        .as_deref()
        .map(Cache::read)
        .transpose()?
        .unwrap_or_default();
    let timestamp = anilist::now();
    let mut by_id = HashMap::new();
    let mut catalogue: Vec<Series> = Vec::new();
    let (mut featured, mut latest, mut new) = (Vec::new(), Vec::new(), Vec::new());
    let mut site_rows = Vec::new();
    for site in &input.sites {
        let home = site
            .home
            .iter()
            .filter(|_| !search)
            .flat_map(|home| &home.components)
            .filter_map(Component::row);
        let lists = site.lists.iter().map(|list| Row {
            title: &list.title,
            listing: list.listing.as_ref(),
            class: if search {
                Class::Other
            } else {
                classify(&list.title, Class::Other)
            },
            featured: false,
            entries: list
                .entries
                .iter()
                .map(|manga| Entry {
                    manga,
                    ..Entry::default()
                })
                .collect(),
        });
        for row in home.chain(lists).filter(|row| row.class != Class::Skip) {
            let mut items = Vec::new();
            let mut scored = HashSet::new();
            for (position, entry) in row.entries.iter().enumerate() {
                let title = entry.manga["title"]
                    .as_str()
                    .ok_or_else(|| anyhow::anyhow!("Missing manga title"))?;
                let key = normalize(title);
                let lower = title.to_lowercase();
                if key.is_empty() || lower.contains("(novel)") || lower.contains("[novel]") {
                    continue; // a banner without a usable title, or a novel listed among manga
                }
                let cached = cache.get(&key, timestamp);
                let id = cached
                    .and_then(Option::as_ref)
                    .and_then(|media| media["id"].as_u64())
                    .map(|id| format!("al:{id}"))
                    .unwrap_or_else(|| format!("t:{key}"));
                let index = *by_id.entry(id.clone()).or_insert_with(|| {
                    catalogue.push(Series::new(&id, title, site, entry, cached));
                    catalogue.len() - 1
                });
                catalogue[index].add(site, entry, title, position)?;
                if row.class == Class::Popular && scored.insert(index) {
                    catalogue[index].popular_score += 1.0 / (1 + position) as f64;
                }
                items.push((index, entry.subtitle.clone()));
            }
            if site_mode {
                let title = match row.title.trim() {
                    "" if row.featured => "Featured",
                    "" => &site.name,
                    title => title,
                };
                site_rows.push((title, items, row.listing.map(Value::to_string)));
                continue;
            }
            if row.featured || row.class == Class::Featured {
                featured.push(items.clone());
            }
            match row.class {
                Class::Latest => latest.push(items),
                Class::New => new.push(items),
                _ => {}
            }
        }
    }
    let allowed: Vec<_> = catalogue
        .iter_mut()
        .map(|series| {
            let adult = series.explicit_adult || series.adult_sites_only;
            series.card["adult"] = json!(adult);
            if !series.anilist_description {
                series.card["description"] = json!(series.site_description);
            }
            let mut seen = HashSet::new();
            series.card["names"]
                .as_array_mut()
                .unwrap()
                .retain(|name| seen.insert(name.clone()));
            input.allow_adult || !adult
        })
        .collect();
    let mut ordered: Vec<_> = (0..catalogue.len())
        .filter(|&index| allowed[index])
        .collect();
    let popularity = |index: usize| {
        catalogue[index].card["popularity"]
            .as_u64()
            .unwrap_or_default()
    };
    let mut shelves = Vec::new();
    let mut categories = Vec::new();
    let mut lookup = Vec::new();
    let mut seen = HashSet::new();
    let mut shelf = |id: &str, title: &str, items: RowItems| {
        if items.is_empty() && id != "genre" {
            return;
        }
        let items: Vec<_> = items
            .into_iter()
            .map(|(index, subtitle)| {
                let series = &catalogue[index];
                if lookup.len() < 60
                    && let Some(raw) = &series.lookup
                    && seen.insert(normalize(raw))
                {
                    lookup.push(raw.clone());
                }
                let mut card = series.card.clone();
                if id == "latest" || site_mode {
                    card["subtitle"] = json!(subtitle);
                }
                card
            })
            .collect();
        shelves.push(json!({"id": id, "title": title, "items": items}));
    };
    let ranked = |indices: Vec<usize>, limit: usize| -> RowItems {
        indices
            .into_iter()
            .take(limit)
            .map(|index| (index, None))
            .collect()
    };
    if site_mode {
        let mut listings = Vec::new();
        for (index, (title, mut items, listing)) in site_rows.into_iter().enumerate() {
            let mut seen = HashSet::new();
            items.retain(|(index, _)| allowed[*index] && seen.insert(*index));
            if !items.is_empty() {
                shelf(&format!("row:{index}"), title, items);
                listings.push(listing);
            }
        }
        for (shelf, listing) in shelves.iter_mut().zip(listings) {
            shelf["listing"] = json!(listing);
        }
    } else if search {
        ordered.sort_by(|&a, &b| {
            catalogue[b]
                .site_ids
                .len()
                .cmp(&catalogue[a].site_ids.len())
                .then(catalogue[a].best_position.cmp(&catalogue[b].best_position))
                .then(popularity(b).cmp(&popularity(a)))
        });
        if ordered.is_empty() {
            shelves.push(json!({"id":"results", "title":"Results", "items":[]}));
        } else {
            shelf("results", "Results", ranked(ordered, usize::MAX));
        }
    } else {
        ordered.sort_by(|&a, &b| {
            catalogue[b]
                .popular_score
                .total_cmp(&catalogue[a].popular_score)
                .then(popularity(b).cmp(&popularity(a)))
        });
        let mut genres: HashMap<String, (&str, Vec<usize>)> = HashMap::new();
        for &index in &ordered {
            for genre in catalogue[index].card["genres"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(Value::as_str)
                .filter(|genre| !genre.is_empty())
            {
                let (_, items) = genres
                    .entry(genre.to_lowercase())
                    .or_insert((genre, Vec::new()));
                if items.last() != Some(&index) {
                    items.push(index);
                }
            }
        }
        let mut genres: Vec<_> = genres.into_iter().collect();
        genres.sort_by(|a, b| b.1.1.len().cmp(&a.1.1.len()).then(a.0.cmp(&b.0)));
        categories.extend(
            genres
                .iter()
                .map(|(_, (name, items))| json!({"name": name, "count": items.len()})),
        );

        if let Some(genre) = &input.genre {
            let key = genre.to_lowercase();
            let items = genres
                .into_iter()
                .find(|(name, _)| *name == key)
                .map(|(_, (_, items))| items)
                .unwrap_or_default();
            shelf("genre", genre, ranked(items, 200));
        } else {
            shelf("featured", "Featured", round_robin(&featured, &allowed, 12));
            shelf(
                "popular",
                "Popular",
                ranked(
                    ordered
                        .iter()
                        .copied()
                        .filter(|&index| catalogue[index].popular_score > 0.0)
                        .collect(),
                    40,
                ),
            );
            shelf("latest", "New chapters", round_robin(&latest, &allowed, 40));
            shelf("new", "New series", round_robin(&new, &allowed, 40));
            for (_, (genre, items)) in genres
                .into_iter()
                .filter(|(_, (_, items))| items.len() >= 6)
                .take(6)
            {
                shelf(&format!("genre:{genre}"), genre, ranked(items, 30));
            }
        }
    }
    Ok(json!({"shelves":shelves, "lookup":lookup, "categories":categories}))
}

pub fn match_page(names: &str, page: &str) -> Result<Value> {
    let names: Vec<String> = serde_json::from_str(names)?;
    let names: Vec<_> = names.iter().map(|name| normalize(name)).collect();
    #[derive(Deserialize)]
    struct Page {
        entries: Vec<Value>,
    }
    let page: Page = serde_json::from_str(page)?;
    let mut matches = Vec::new();
    for manga in page.entries {
        let title = normalize(
            manga["title"]
                .as_str()
                .ok_or_else(|| anyhow::anyhow!("Missing manga title"))?,
        );
        let score = names
            .iter()
            .map(|name| similarity(name, &title))
            .fold(0.0, f64::max);
        if score >= 0.9 {
            matches.push((score, serde_json::to_string(&manga)?));
        }
    }
    matches.sort_by(|a, b| b.0.total_cmp(&a.0));
    Ok(json!({"matches":matches.into_iter().map(|(_, manga)| manga).collect::<Vec<_>>()}))
}

#[cfg(test)]
mod tests {
    #[test]
    fn description_keeps_paragraphs_without_gaps() {
        let text = super::plain_description("All.<br>\n<br>\n\n(Source: WEBTOON, edited)");
        assert_eq!(text, "All.\n\n(Source: WEBTOON, edited)");
    }

    use super::*;

    fn manga(title: &str) -> Value {
        json!({"key":title, "title":title})
    }

    fn row(title: &str, names: &[&str]) -> Value {
        json!({"title":title, "entries":names.iter().map(|name| manga(name)).collect::<Vec<_>>()})
    }

    fn site(id: &str, adult: bool, lists: Vec<Value>) -> Value {
        json!({"id":id, "name":id, "adult":adult, "lists":lists})
    }

    fn titles(store: &Value, id: &str) -> Vec<String> {
        store["shelves"]
            .as_array()
            .unwrap()
            .iter()
            .find(|shelf| shelf["id"] == id)
            .unwrap()["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| item["title"].as_str().unwrap().to_owned())
            .collect()
    }

    #[test]
    fn site_keeps_row_order_titles_subtitles_and_listings() {
        let listing = json!({"id": "updates", "name": "Updates"});
        let link = |title: &str, subtitle: &str| json!({"value": {"Manga": manga(title)}, "subtitle": subtitle});
        let input = json!({
            "mode": "site",
            "allow_adult": false,
            "sites": [{
                "id": "example", "name": "Example", "adult": false,
                "home": {"components": [
                    {"title": "Novels", "value": {"BigScroller": {"entries": [manga("Skipped")]}}},
                    {"title": "   ", "value": {"ImageScroller": {"links": [link("Beta", "Spotlight")]}}},
                    {"title": "Empty", "value": {"Scroller": {"entries": []}}},
                    {"title": "  Recent editions  ", "value": {"MangaList": {
                        "listing": listing,
                        "entries": [link("Beta", "Ch. 8"), link("Alpha", "Ch. 2"), link("Beta", "Ch. 1")]
                    }}}
                ]},
                "lists": [{"title": "", "entries": [manga("Beta")], "listing": ["full"]}]
            }]
        });
        let store = build(&input.to_string()).unwrap();
        let shelves = store["shelves"].as_array().unwrap();
        assert_eq!(
            shelves
                .iter()
                .map(|shelf| (&shelf["id"], &shelf["title"]))
                .collect::<Vec<_>>(),
            vec![
                (&json!("row:0"), &json!("Featured")),
                (&json!("row:2"), &json!("Recent editions")),
                (&json!("row:3"), &json!("Example"))
            ]
        );
        assert_eq!(titles(&store, "row:2"), ["Beta", "Alpha"]);
        assert_eq!(shelves[0]["items"][0]["subtitle"], "Spotlight");
        assert_eq!(shelves[1]["items"][0]["subtitle"], "Ch. 8");
        assert_eq!(shelves[1]["items"][1]["subtitle"], "Ch. 2");
        assert!(shelves[2]["items"][0]["subtitle"].is_null());
        assert_eq!(shelves[0]["listing"], Value::Null);
        assert_eq!(shelves[1]["listing"], listing.to_string());
        assert_eq!(shelves[2]["listing"], json!(["full"]).to_string());
        assert_eq!(store["categories"], json!([]));
        assert_eq!(store["lookup"], json!(["Beta", "Alpha"]));
        println!("{store}");
    }

    #[test]
    fn categories_count_visible_series_once_and_sort_by_count_then_name() {
        let mut input = json!({"mode":"home","allow_adult":false,"sites":[
            site("a", false, vec![json!({"title":"Other","entries":[
                {"title":"First","tags":["sci fi","SCI FI","zebra"]},
                {"title":"Second","tags":["Sci Fi","action"]}
            ]})]),
            site("b", false, vec![row("Popular", &["First"])]),
            site("adult", true, vec![json!({"title":"Other","entries":[{"title":"Hidden","tags":["hidden"]}]})])
        ]});
        let store = build(&input.to_string()).unwrap();
        assert_eq!(
            store["categories"],
            json!([
                {"name":"Sci Fi","count":2},{"name":"Action","count":1},{"name":"Zebra","count":1}
            ])
        );
        input["mode"] = json!("search");
        input["genre"] = json!("sci fi");
        let store = build(&input.to_string()).unwrap();
        assert_eq!(store["categories"], json!([]));
        assert_eq!(store["shelves"][0]["id"], "results");
    }

    #[test]
    fn genre_page_matches_case_insensitively_ranks_and_caps_items() {
        let entries: Vec<_> = (0..202)
            .map(|index| json!({"title":format!("Series {index}"),"tags":["ACTION"]}))
            .collect();
        let mut input = json!({"mode":"home","genre":"aCtIoN","allow_adult":false,"sites":[
            site("a", false, vec![
                json!({"title":"Other","entries":entries}),
                row("Popular", &["Outside", "Series 201", "Series 200"])
            ])
        ]});
        let store = build(&input.to_string()).unwrap();
        let items = titles(&store, "genre");
        assert_eq!(store["shelves"].as_array().unwrap().len(), 1);
        assert_eq!(store["shelves"][0]["title"], "aCtIoN");
        assert_eq!(items.len(), 200);
        assert_eq!(&items[..3], ["Series 201", "Series 200", "Series 0"]);
        assert_eq!(items.last().unwrap(), "Series 197");
        assert_eq!(store["categories"], json!([{"name":"Action","count":202}]));

        input["genre"] = json!("Unknown");
        let store = build(&input.to_string()).unwrap();
        assert_eq!(
            store["shelves"],
            json!([{"id":"genre","title":"Unknown","items":[]}])
        );
    }

    #[test]
    fn titles_fold_and_use_character_distance() {
        assert_eq!(
            normalize(" The Straße [Vol. 2] & ‘Æon’ 【限定】 "),
            "strasse and aeon"
        );
        assert_eq!(normalize("【Élan】"), "elan");
        assert_eq!(normalize("The Cafe\u{301} (extra [nested])"), "cafe");
        assert_eq!(normalize("日本語『漫画』"), "日本語 漫画");
        assert_eq!(similarity("鬼滅の刃abcdef", "鬼滅の刃abcdeX"), 0.9);
        assert!(similarity("abcdefghi", "abcdefghZ") < 0.9);
    }

    #[test]
    fn classifies_contract_examples() {
        for (class, titles) in [
            (
                Class::Popular,
                &[
                    "Trending Comics",
                    "Popular This Week",
                    "Top Rated",
                    "Most Bookmarked This Week",
                    "Popular Today",
                    "POPULAR MANGA",
                    "Most Read",
                    "Top Weekly Ranking",
                    "今日のランキング",
                    "総合ランキング",
                    "Most Tracked",
                    "Rising",
                ][..],
            ),
            (
                Class::Latest,
                &[
                    "Latest Updates",
                    "Recently Updated",
                    "Hot Updates",
                    "Latest Comics",
                    "LATEST MANGA UPDATES",
                    "Latest Chapter Updates",
                ],
            ),
            (
                Class::New,
                &[
                    "New Series",
                    "Recently Added",
                    "Recently Added Titles",
                    "Hot Arrivals",
                    "This Season",
                    "Seasonal: Fall 2026",
                    "Popular New Titles",
                ],
            ),
            (
                Class::Featured,
                &[
                    "Featured",
                    "Staff Picks",
                    "Editor Picks",
                    "Recommended",
                    "Titles Recommended",
                    "Spotlight: Mystery",
                    "Hidden Gems",
                    "Binge-Worthy",
                ],
            ),
            (
                Class::Skip,
                &["Novels", "Most Popular Novels", "Latest Novels"],
            ),
            (
                Class::Other,
                &[
                    "Completed Series",
                    "Self-Published",
                    "無料キャンペーン・復刻連載",
                ],
            ),
        ] {
            for title in titles {
                assert!(classify(title, Class::Other) == class, "{title}");
            }
        }
    }

    #[test]
    fn merges_sources_ranks_rows_and_filters_adult_series() {
        let mut input = json!({"mode":"home", "allow_adult":false, "sites":[
            site("a", false, vec![
                row("Popular", &["Alpha", "Beta", "Gamma"]),
                row("Featured", &["Alpha", "Beta", "Gamma"]),
                json!({"title":"Latest", "entries":[{"key":"forced","title":"Explicit","content_rating":"NSFW"}]}),
            ]),
            site("b", false, vec![
                row("Trending", &["Beta", "Gamma", "The Alpha"]),
                row("Staff Picks", &["Beta", "Delta", "The Alpha"]),
                row("Latest", &["Explicit", "Shared"]),
            ]),
            site("c", true, vec![row("Latest", &["Adult Only", "Shared"])]),
        ]});
        let store = build(&input.to_string()).unwrap();
        assert_eq!(titles(&store, "popular"), ["Beta", "Alpha", "Gamma"]);
        assert_eq!(
            titles(&store, "featured"),
            ["Alpha", "Beta", "Delta", "Gamma"]
        );
        assert_eq!(titles(&store, "latest"), ["Shared"]);
        assert_eq!(
            store["shelves"][0]["items"][0]["sources"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
        assert_eq!(
            store["lookup"],
            json!(["Alpha", "Beta", "Delta", "Gamma", "Shared"])
        );
        input["allow_adult"] = json!(true);
        let store = build(&input.to_string()).unwrap();
        assert_eq!(
            titles(&store, "latest"),
            ["Explicit", "Adult Only", "Shared"]
        );
    }

    #[test]
    fn cached_aliases_merge_and_search_orders_by_sites_then_position() {
        let mut input = json!({"mode":"search","allow_adult":false,"sites":[
            site("a",false,vec![row("Novels", &["Alpha","X","Demon Slayer","Y"])]),
            site("b",false,vec![row("Results", &["Y","Kimetsu no Yaiba","Demon Slayer"])]),
        ]});
        assert_eq!(
            titles(&build(&input.to_string()).unwrap(), "results"),
            ["Y", "Demon Slayer", "Alpha", "X", "Kimetsu no Yaiba"]
        );
        let path =
            std::env::temp_dir().join(format!("chika-store-test-{}.json", std::process::id()));
        let media = json!({"id":87216,"title":{"english":"Demon Slayer: Kimetsu no Yaiba","romaji":"Kimetsu no Yaiba"},
            "synonyms":["Kimetsu no Yaiba"],"popularity":123,"description":"<i>Fight</i><br /> &amp; win"});
        let entry = json!({"at":anilist::now(),"media":media});
        std::fs::write(
            &path,
            json!({"version":1,"entries":{"demon slayer":entry,"kimetsu no yaiba":entry,
            "alpha":{"at":anilist::now(),"media":null}}})
            .to_string(),
        )
        .unwrap();
        input["anilist_cache"] = json!(path);
        let result = build(&input.to_string());
        std::fs::remove_file(path).unwrap();
        let store = result.unwrap();
        assert_eq!(
            titles(&store, "results"),
            ["Y", "Demon Slayer: Kimetsu no Yaiba", "Alpha", "X"]
        );
        let merged = &store["shelves"][0]["items"][1];
        assert_eq!(merged["id"], "al:87216");
        assert_eq!(merged["description"], "Fight\n& win");
        assert_eq!(
            merged["names"],
            json!([
                "Demon Slayer: Kimetsu no Yaiba",
                "Kimetsu no Yaiba",
                "Demon Slayer"
            ])
        );
        assert_eq!(store["lookup"], json!(["Y", "X"]));
    }

    #[test]
    fn chapter_subtitle_is_specific_to_latest_row() {
        let store = build(&json!({"mode":"home","allow_adult":false,"sites":[{
            "id":"a","name":"A","adult":false,"home":{"components":[
                {"title":"Trending","value":{"ImageScroller":{"links":[{"value":{"Manga":manga("Alpha")},"image_url":"cover","subtitle":"Link"}]}}},
                {"value":{"MangaChapterList":{"entries":[{"manga":manga("Alpha"),"chapter":{"chapter_number":2.5}}]}}}
            ]}
        }]}).to_string()).unwrap();
        assert_eq!(store["shelves"][0]["id"], "featured");
        let card = &store["shelves"][0]["items"][0];
        assert_eq!(card["cover"], json!({"url":"cover","site":"a"}));
        assert_eq!(card["sources"][0]["chapter_json"], Value::Null);
        assert_eq!(store["shelves"][2]["items"][0]["subtitle"], "Ch. 2.5");
    }

    #[test]
    fn matches_exact_first_then_fuzzy() {
        let result = match_page(r#"["abcdefghij", "別の名前"]"#,
            &json!({"entries":[manga("abcdefghiX"),manga("abcdefghYY"),manga("The ABCDEFGHIJ [2]"),manga("別の名前")],
            "has_next_page":false}).to_string()).unwrap();
        let titles: Vec<_> = result["matches"]
            .as_array()
            .unwrap()
            .iter()
            .map(|item| {
                serde_json::from_str::<Value>(item.as_str().unwrap()).unwrap()["title"].clone()
            })
            .collect();
        assert_eq!(titles, ["The ABCDEFGHIJ [2]", "別の名前", "abcdefghiX"]);
    }
}
