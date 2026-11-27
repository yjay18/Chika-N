use anyhow::{Context, Result, bail, ensure};
use chika_player::{Manga, Source, SourceList};
use std::{
    env, fs,
    path::{Path, PathBuf},
};

const USAGE: &str = "Usage: chika-player [-v] info <addon.aix> | list <list-url> | install <list-url> <id> | search <id|addon.aix> <query> [--page N] | chapters <id|addon.aix> <manga-key> | download <id|addon.aix> <manga-key> <chapter-key> [--out DIR]";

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
