use crate::{Chapter, Manga, PageContent, Source, Viewer};
use anyhow::{Context, Result, ensure};
use std::{
    fs::{self, File},
    io::Write,
    path::{Path, PathBuf},
};
use zip::{ZipWriter, write::SimpleFileOptions};

fn comic_info(manga: &Manga, chapter: &Chapter) -> String {
    let mut xml = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ComicInfo>\n");
    let number = chapter.chapter_number.map(|n| n.to_string());
    let volume = chapter.volume_number.map(|n| n.to_string());
    let writer = manga.authors.as_ref().map(|names| names.join(", "));
    for (tag, text) in [
        ("Series", Some(manga.title.as_str())),
        ("Number", number.as_deref()),
        ("Volume", volume.as_deref()),
        ("Title", chapter.title.as_deref()),
        ("Writer", writer.as_deref()),
        ("Web", chapter.url.as_deref()),
        (
            "Manga",
            (manga.viewer == Viewer::RightToLeft).then_some("YesAndRightToLeft"),
        ),
    ] {
        let Some(text) = text else { continue };
        xml.push_str(&format!("  <{tag}>"));
        for ch in text.chars() {
            match ch {
                '&' => xml.push_str("&amp;"),
                '<' => xml.push_str("&lt;"),
                '>' => xml.push_str("&gt;"),
                '\u{9}'
                | '\u{a}'
                | '\u{d}'
                | '\u{20}'..='\u{d7ff}'
                | '\u{e000}'..='\u{fffd}'
                | '\u{10000}'..='\u{10ffff}' => xml.push(ch),
                _ => {}
            }
        }
        xml.push_str(&format!("</{tag}>\n"));
    }
    xml.push_str("</ComicInfo>\n");
    xml
}

pub(crate) fn download(
    source: &mut Source,
    manga: &Manga,
    chapter: &Chapter,
    out_dir: &Path,
    mut progress: impl FnMut(i32, i32),
) -> Result<PathBuf> {
    let mut title = String::new();
    for ch in manga.title.chars() {
        if title.len() + ch.len_utf8() > 180 {
            break;
        }
        title.push(if ch.is_control() || "/\\:*?\"<>|".contains(ch) {
            '_'
        } else {
            ch
        });
    }
    let title = title.trim_matches([' ', '.']);
    let title = if title.is_empty() { "Untitled" } else { title };
    let number = chapter
        .chapter_number
        .map_or_else(|| "unknown".into(), |n| n.to_string());
    let path = out_dir.join(format!("{title} - Ch {number}.cbz"));
    fs::create_dir_all(out_dir)?;
    let temp = out_dir.join(format!(
        ".{title} - Ch {number}.{}.part",
        std::process::id()
    ));
    let file = File::options().create_new(true).write(true).open(&temp)?;
    let mut pages = Vec::new();
    let result = (|| {
        pages = source.pages(manga, chapter)?;
        let mut zip = ZipWriter::new(file);
        let mut count = 0;
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        let digits = pages.len().to_string().len().max(3);
        let total = i32::try_from(pages.len())?;
        let mut done = 0;
        for batch in pages.chunks(6) {
            let requests = batch
                .iter()
                .map(|page| match &page.content {
                    PageContent::Url(url, context) => {
                        source.image_request(url, context.as_ref()).map(Some)
                    }
                    _ => Ok(None),
                })
                .collect::<Result<Vec<_>>>()?;
            use crate::imports::net::{execute, request_builder};
            let host = source.store.data_mut();
            let scheduled = requests
                .into_iter()
                .map(|request| {
                    request
                        .map(|request| {
                            let builder = request_builder(&host.client, &request)?;
                            Ok((request, builder, host.schedule_request()))
                        })
                        .transpose()
                })
                .collect::<Result<Vec<_>>>()?;
            let jar = host.jar.clone();
            std::thread::scope(|scope| -> Result<()> {
                let jobs: Vec<_> = scheduled
                    .into_iter()
                    .map(|entry| {
                        entry.map(|(request, builder, start)| {
                            let jar = &jar;
                            let job = scope.spawn(move || {
                                std::thread::sleep(
                                    start.saturating_duration_since(std::time::Instant::now()),
                                );
                                execute(builder, jar, crate::host::solve)
                            });
                            (request, job)
                        })
                    })
                    .collect();
                for (page, job) in batch.iter().zip(jobs) {
                    let image = match (&page.content, job) {
                        (PageContent::Url(_, context), Some((request, job))) => {
                            let response = job
                                .join()
                                .map_err(|_| anyhow::anyhow!("Image fetch panicked"))??;
                            Some(source.finish_image(request, response, context.as_ref()))
                        }
                        (PageContent::Image(_), _) => Some(source.page_image(page)),
                        _ => {
                            eprintln!(
                                "warning: skipping unsupported text or ZIP page {}",
                                done + 1
                            );
                            None
                        }
                    };
                    if let Some(image) = image {
                        let (bytes, ext) =
                            image.with_context(|| format!("Downloading page {}", done + 1))?;
                        count += 1;
                        zip.start_file(format!("{count:0digits$}.{ext}"), options)?;
                        zip.write_all(&bytes)?;
                    }
                    done += 1;
                    progress(done, total);
                }
                Ok(())
            })?;
        }
        ensure!(count > 0, "Chapter contains no supported images");
        zip.start_file("ComicInfo.xml", options)?;
        zip.write_all(comic_info(manga, chapter).as_bytes())?;
        zip.finish()?;
        fs::rename(&temp, &path)?;
        Ok(path)
    })();
    for page in pages {
        if let PageContent::Image(rid) = page.content {
            source.store.data_mut().store.remove(rid);
        }
    }
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn comic_info_has_chika_metadata_and_escaped_xml() {
        let manga = Manga {
            title: "A & B".into(),
            authors: Some(vec!["Ada".into(), "Ben".into()]),
            viewer: Viewer::RightToLeft,
            ..Manga::default()
        };
        let chapter = Chapter {
            chapter_number: Some(1.5),
            volume_number: Some(2.0),
            title: Some("<Start>".into()),
            url: Some("https://example.org/?a=1&b=2".into()),
            ..Chapter::default()
        };
        let xml = comic_info(&manga, &chapter);
        for field in [
            "<Series>A &amp; B</Series>",
            "<Number>1.5</Number>",
            "<Volume>2</Volume>",
            "<Title>&lt;Start&gt;</Title>",
            "<Writer>Ada, Ben</Writer>",
            "<Web>https://example.org/?a=1&amp;b=2</Web>",
            "<Manga>YesAndRightToLeft</Manga>",
        ] {
            assert!(xml.contains(field), "{xml}");
        }
    }
}
