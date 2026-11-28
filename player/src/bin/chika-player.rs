use anyhow::{Context, Result, bail, ensure};
use chika_player::{HomeComponentValue, Manga, Source, SourceList};
use serde_json::{Value, json};
use std::{
    env, fs,
    path::{Path, PathBuf},
};

const USAGE: &str = "Usage: chika-player [-v] info <addon.aix> | home <addon.aix> [--json] | listing <addon.aix> <listing-id> | build <store-input.json> | anilist <cache.json> <title>... | store <cache.json> <addon.aix>... | list <list-url> | install <list-url> <id> | search <id|addon.aix> <query> [--page N] | chapters <id|addon.aix> <manga-key> | download <id|addon.aix> <manga-key> <chapter-key> [--out DIR]";

fn addons() -> Result<PathBuf> {
    if let Some(home) = env::var_os("CHIKA_N_HOME") {
        return Ok(PathBuf::from(home).join("addons"));
    }
    let home = PathBuf::from(env::var_os("HOME").context("HOME is unset")?);
    Ok(home.join(if cfg!(target_os = "macos") {
        "Library/Application Support/Chika-N/addons"
    } else {
        ".chika-n/addons"
    }))
}

fn install_path(id: &str) -> Result<PathBuf> {
    ensure!(
        !id.is_empty()
            && id != "."
            && id != ".."
            && id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)),
        "Invalid add-on ID"
    );
    Ok(addons()?.join(format!("{id}.aix")))
}

fn cell(text: &str) -> String {
    text.replace(['\r', '\n', '\t'], " ")
}

fn with_source(
    path: &str,
    verbose: bool,
    action: impl FnOnce(&mut Source) -> Result<()>,
) -> Result<()> {
    let path = if path.ends_with(".aix") || Path::new(path).is_file() {
        PathBuf::from(path)
    } else {
        install_path(path)?
    };
    let mut source =
        Source::load(fs::read(&path).with_context(|| format!("Reading {}", path.display()))?)?;
    let result = action(&mut source);
    if verbose {
        eprint!("{}", source.take_log());
    }
    result
}

fn store_command(cache: &str, paths: &[&str], verbose: bool) -> Result<()> {
    ensure!(!paths.is_empty(), "{USAGE}");
    let mut sites = Vec::new();
    for path in paths {
        with_source(path, verbose, |source| {
            let home = if source.exports().iter().any(|name| name == "get_home") {
                Some(source.home()?)
            } else {
                None
            };
            let mut lists = Vec::new();
            if home.as_ref().is_none_or(|layout| {
                layout.components.iter().all(|row| chika_player::is_empty_row(&row.value))
            }) && let Some(listing) = source.listings()?.into_iter().next() {
                lists.push(json!({"title":listing.name,"entries":source.listing(&listing, 1)?.entries}));
            }
            let info = source.info();
            sites.push(json!({
                "id":info.id,"name":info.name,"adult":info.content_rating == Some(2),
                "home":home,"lists":lists
            }));
            Ok(())
        })?;
    }
    let input = json!({"mode":"home","allow_adult":false,"anilist_cache":cache,"sites":sites});
    let input = serde_json::to_string(&input)?;
    let store = chika_player::store::build(&input)?;
    let titles: Vec<String> = serde_json::from_value(store["lookup"].clone())?;
    chika_player::anilist::lookup(Path::new(cache), &titles)?;
    let store = chika_player::store::build(&input)?;
    for shelf in store["shelves"].as_array().into_iter().flatten() {
        println!("{}", shelf["title"].as_str().unwrap_or_default());
        for item in shelf["items"].as_array().into_iter().flatten().take(10) {
            println!("  {} [{} sites] ({})",
                item["title"].as_str().unwrap_or_default(),
                item["sources"].as_array().map_or(0, Vec::len),
                item["id"].as_str().unwrap_or_default());
        }
    }
    Ok(())
}

fn run() -> Result<()> {
    let mut args: Vec<_> = env::args().skip(1).collect();
    let verbose = args.first().is_some_and(|arg| arg == "-v");
    if verbose {
        args.remove(0);
    }
    let args: Vec<_> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        ["--help" | "-h"] => println!("{USAGE}"),
        ["info", path] => with_source(path, verbose, |source| {
            let info = source.info();
            println!(
                "{}\t{}\t{}\t{}\t{}",
                info.id,
                cell(&info.name),
                info.version,
                info.languages.join(","),
                source.exports().join(",")
            );
            Ok(())
        })?,
        ["home", path] | ["home", path, "--json"] => with_source(path, verbose, |source| {
            let layout = source.home()?;
            if args.len() == 3 {
                println!("{}", serde_json::to_string(&layout)?);
            } else {
                for component in layout.components {
                    use HomeComponentValue::*;
                    let (kind, count) = match component.value {
                        ImageScroller { links, .. } => ("ImageScroller", links.len()),
                        BigScroller { entries, .. } => ("BigScroller", entries.len()),
                        Scroller { entries, .. } => ("Scroller", entries.len()),
                        MangaList { entries, .. } => ("MangaList", entries.len()),
                        MangaChapterList { entries, .. } => ("MangaChapterList", entries.len()),
                        Filters(items) => ("Filters", items.len()),
                        Links(links) => ("Links", links.len()),
                    };
                    println!(
                        "{}\t{kind}\t{count}",
                        cell(component.title.as_deref().unwrap_or_default())
                    );
                }
            }
            Ok(())
        })?,
        ["listing", path, id] => with_source(path, verbose, |source| {
            let listing = source
                .listings()?
                .into_iter()
                .find(|listing| listing.id == *id)
                .with_context(|| format!("No listing {id}"))?;
            for manga in source.listing(&listing, 1)?.entries {
                println!("{}\t{}", cell(&manga.key), cell(&manga.title));
            }
            Ok(())
        })?,
        ["build", input] => {
            let store = chika_player::store::build(&std::fs::read_to_string(input)?)?;
            for shelf in store["shelves"].as_array().into_iter().flatten() {
                println!("{}\t{}", cell(shelf["title"].as_str().unwrap_or_default()), shelf["items"].as_array().map_or(0, Vec::len));
            }
            println!("lookup\t{}", store["lookup"].as_array().map_or(0, Vec::len));
        }
        ["store", cache, paths @ ..] => store_command(cache, paths, verbose)?,
        ["anilist", cache, raw @ ..] => {
            ensure!(!raw.is_empty(), "{USAGE}");
            let titles: Vec<String> = raw.iter().map(|title| (*title).to_owned()).collect();
            let result = chika_player::anilist::lookup(Path::new(cache), &titles)?;
            for title in titles {
                let key = chika_player::store::normalize(&title);
                match result["found"].get(&key) {
                    None => println!("{title}: not looked up (limit)"),
                    Some(Value::Null) => println!("{title}: no match"),
                    Some(media) => {
                        let name = media["title"]["english"].as_str().filter(|name| !name.trim().is_empty())
                            .or_else(|| media["title"]["romaji"].as_str()).unwrap_or_default();
                        println!("{title}: {} {name}", media["id"]);
                    }
                }
            }
        }
        ["list", url] => {
            for item in SourceList::fetch(url)?.sources {
                println!(
                    "{}\t{}\t{}\t{}",
                    item.id,
                    cell(&item.name),
                    item.version,
                    item.languages.join(",")
                );
            }
        }
        ["install", url, id] => {
            let path = install_path(id)?;
            let entry = SourceList::fetch(url)?
                .sources
                .into_iter()
                .find(|entry| entry.id == *id)
                .context("Add-on ID was not found")?;
            let bytes = entry.download()?;
            let mut source = Source::load(&bytes)?;
            ensure!(
                source.info().id == *id,
                "Downloaded package ID does not match index"
            );
            if verbose {
                eprint!("{}", source.take_log());
            }
            fs::create_dir_all(addons()?)?;
            let temp = path.with_extension(format!("{}.part", std::process::id()));
            use std::io::Write;
            let mut file = fs::File::options()
                .create_new(true)
                .write(true)
                .open(&temp)?;
            let result = file
                .write_all(&bytes)
                .and_then(|()| fs::rename(&temp, &path));
            if result.is_err() {
                let _ = fs::remove_file(temp);
            }
            result?;
            println!("{id}\t{}", path.display());
        }
        ["search", path, query, rest @ ..] => {
            let page: i32 = match rest {
                [] => 1,
                ["--page", value] => value.parse().context("Invalid page number")?,
                _ => bail!("{USAGE}"),
            };
            ensure!(page > 0, "Page must be positive");
            with_source(path, verbose, |source| {
                for manga in source.search(query, page)?.entries {
                    println!("{}\t{}", cell(&manga.key), cell(&manga.title));
                }
                Ok(())
            })?;
        }
        ["chapters", path, key] => with_source(path, verbose, |source| {
            let manga = source.manga_update(
                &Manga {
                    key: (*key).into(),
                    ..Manga::default()
                },
                false,
                true,
            )?;
            for chapter in manga.chapters.unwrap_or_default() {
                println!(
                    "{}\t{}\t{}",
                    cell(&chapter.key),
                    chapter
                        .chapter_number
                        .map_or_else(String::new, |n| n.to_string()),
                    cell(chapter.title.as_deref().unwrap_or(""))
                );
            }
            Ok(())
        })?,
        ["download", path, manga_key, chapter_key, rest @ ..] => {
            let out = match rest {
                [] => ".",
                ["--out", dir] => dir,
                _ => bail!("{USAGE}"),
            };
            with_source(path, verbose, |source| {
                let manga = source.manga_update(
                    &Manga {
                        key: (*manga_key).into(),
                        ..Manga::default()
                    },
                    true,
                    true,
                )?;
                let chapter = manga
                    .chapters
                    .as_deref()
                    .unwrap_or_default()
                    .iter()
                    .find(|chapter| chapter.key == *chapter_key)
                    .context("Chapter key was not found")?;
                ensure!(!chapter.locked, "Chapter is locked");
                let output = source.download_chapter_cbz(&manga, chapter, out)?;
                println!("{}\t{}", cell(chapter_key), output.display());
                Ok(())
            })?;
        }
        _ => bail!("{USAGE}"),
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("error: {error:#}");
        std::process::exit(1);
    }
}
