pub mod anilist;
pub mod store;
mod cbz;
mod ffi;
mod host;
mod imports;
mod libs;
mod package;
mod settings;
mod wire;

use aidoku::HomePartialResult;
pub use aidoku::{Chapter, FilterValue, HomeComponentValue, HomeLayout, Listing, Manga, Viewer};
pub use package::{SourceInfo, SourceList, SourceListEntry};
pub use wire::{MangaPageResult, Page, PageContent};

use anyhow::{Context, Result, anyhow, bail, ensure};
use libs::{FFIResult, HostState, HttpMethod, ImageData, NetRequest, Ptr, Rid, StoreItem};
use serde::{Serialize, de::DeserializeOwned};
use std::path::{Path, PathBuf};
use wasmi::{Engine, ExternType, Instance, Linker, Module, Store, Val, WasmParams};

pub struct Source {
    info: SourceInfo,
    settings: serde_json::Value,
    exports: Vec<String>,
    instance: Instance,
    store: Store<HostState>,
}

impl Source {
    pub fn load(aix_bytes: impl AsRef<[u8]>) -> Result<Self> {
        Self::load_with_settings(aix_bytes.as_ref(), Default::default())
    }

    fn load_with_settings(
        bytes: &[u8],
        values: serde_json::Map<String, serde_json::Value>,
    ) -> Result<Self> {
        let (wasm, info, mut defaults, settings) = package::load(bytes)?;
        for (key, value) in values {
            if let Some(item) = settings::find(&settings, &key) {
                settings::apply(&mut defaults, item, &key, value)?;
            }
        }
        let engine = Engine::default();
        let module = Module::new(&engine, &wasm[..]).context("Reading add-on WebAssembly")?;
        let jar = std::sync::Arc::new(reqwest::cookie::Jar::default());
        let mut store = Store::new(
            &engine,
            HostState {
                store: Default::default(),
                defaults,
                stdout: String::new(),
                client: imports::net::client(jar.clone())?,
                jar,
                partial_results: Vec::new(),
                network_error: None,
                cloudflare: None,
                interval: std::time::Duration::ZERO,
                next_request: None,
            },
        );
        let mut linker = Linker::new(&engine);
        imports::register(&mut linker)?;
        for import in module.imports() {
            let (namespace, name) = (import.module(), import.name());
            let registered = match import.ty() {
                ExternType::Func(ty) => {
                    let results = ty.results().to_vec();
                    linker.func_new(namespace, name, ty.clone(), move |_, _, out| {
                        for (value, ty) in out.iter_mut().zip(&results) {
                            *value = match Val::default_for_ty(*ty) {
                                Val::I32(_) => Val::I32(-1),
                                Val::I64(_) => Val::I64(-1),
                                Val::F32(_) => Val::F32((-1.0f32).into()),
                                Val::F64(_) => Val::F64((-1.0f64).into()),
                                other => other,
                            };
                        }
                        Ok(())
                    })
                }
                ExternType::Global(ty) => linker.define(
                    namespace,
                    name,
                    wasmi::Global::new(
                        &mut store,
                        Val::default_for_ty(ty.content()),
                        ty.mutability(),
                    ),
                ),
                ExternType::Table(ty) => linker.define(
                    namespace,
                    name,
                    wasmi::Table::new(&mut store, *ty, wasmi::Ref::null(ty.element()))?,
                ),
                ExternType::Memory(ty) => {
                    linker.define(namespace, name, wasmi::Memory::new(&mut store, *ty)?)
                }
            };
            // Registered Aidoku functions take precedence over generic fallbacks.
            match registered {
                Ok(_) | Err(wasmi::errors::LinkerError::DuplicateDefinition { .. }) => {}
                Err(error) => return Err(error.into()),
            }
        }
        let exports = module
            .exports()
            .map(|item| item.name().to_owned())
            .collect();
        let instance = linker
            .instantiate_and_start(&mut store, &module)
            .context("Instantiating add-on")?;
        instance
            .get_typed_func::<(), ()>(&store, "start")?
            .call(&mut store, ())
            .context("Starting add-on")?;
        Ok(Self {
            info,
            settings,
            exports,
            instance,
            store,
        })
    }

    pub fn info(&self) -> &SourceInfo {
        &self.info
    }
    pub fn exports(&self) -> &[String] {
        &self.exports
    }
    pub fn take_log(&mut self) -> String {
        std::mem::take(&mut self.store.data_mut().stdout)
    }

    fn has(&self, name: &str) -> bool {
        self.exports.iter().any(|export| export == name)
    }

    fn arg(&mut self, value: &impl Serialize) -> Result<Rid> {
        Ok(self.store.data_mut().store.store_encoded(value)?)
    }

    fn call<T: DeserializeOwned>(
        &mut self,
        name: &str,
        args: impl WasmParams,
        descriptors: &[Rid],
    ) -> Result<T> {
        self.store.data_mut().partial_results.clear();
        self.store.data_mut().network_error = None;
        self.store.data_mut().cloudflare = None;
        let result = (|| {
            let func = self
                .instance
                .get_typed_func::<_, i32>(&self.store, name)
                .with_context(|| format!("Missing or incompatible export {name}"))?;
            let pointer = func.call(&mut self.store, args);

            let pointer = pointer.context("WebAssembly execution failed")?;
            if pointer < 0 {
                let description = match pointer {
                    -1 => "invalid argument",
                    -2 => "unsupported operation or invalid argument",
                    -3 => "network request failed",
                    -4 => "HTML operation failed",
                    -5 => "JavaScript operation failed",
                    -6 => "canvas operation failed",
                    -7 => "invalid UTF-8",
                    -8 => "invalid JSON",
                    -9 => "deserialization failed",
                    _ => "unknown add-on error",
                };
                bail!("{description} (code {pointer})");
            }
            let free = self
                .instance
                .get_typed_func::<i32, ()>(&self.store, "free_result")?;
            let result = self
                .instance
                .get_memory(&self.store, "memory")
                .ok_or_else(|| anyhow!("Add-on exports no memory"))
                .and_then(|memory| decode_result(memory.data(&self.store), pointer as usize));
            let freed = free.call(&mut self.store, pointer);
            let value = result?;
            freed.context("Freeing add-on result")?;
            Ok(value)
        })();
        for rid in descriptors {
            self.store.data_mut().store.remove(*rid);
        }
        // The add-on read a check or block page instead of content, so what it returned is wrong.
        if let Some(note) = self.store.data_mut().cloudflare.take() {
            return Err(anyhow!("{note}"));
        }
        let network_error = self.store.data_mut().network_error.take();
        result.with_context(|| match network_error {
            Some(error) => format!("{name} failed ({error})"),
            None => format!("{name} failed"),
        })
    }

    pub fn search(&mut self, query: &str, page: i32) -> Result<MangaPageResult> {
        self.search_with_filters(Some(query), page, &[])
    }

    pub fn search_with_filters(
        &mut self,
        query: Option<&str>,
        page: i32,
        filters: &[FilterValue],
    ) -> Result<MangaPageResult> {
        let filters = self.arg(&filters)?;
        let query = query.map_or(-1, |value| {
            self.store
                .data_mut()
                .store
                .store(StoreItem::String(value.into()))
        });
        self.call(
            "get_search_manga_list",
            (query, page, filters),
            &[query, filters],
        )
    }

    pub fn home(&mut self) -> Result<HomeLayout> {
        ensure!(self.has("get_home"), "This add-on has no home page");
        let mut layout: HomeLayout = self.call("get_home", (), &[])?;
        let partials = std::mem::take(&mut self.store.data_mut().partial_results);
        // Add-ons send their rows as partial results, then return either nothing or the bare
        // layout. A returned layout keeps its rows; partial rows only fill the empty ones.
        let returned = !layout.components.is_empty();
        for payload in partials {
            match postcard::from_bytes(&payload) {
                Ok(HomePartialResult::Layout(partial)) if !returned => layout = partial,
                Ok(HomePartialResult::Component(component)) => {
                    match layout.components.iter_mut().find(|row| row.title == component.title) {
                        Some(row) if !returned || is_empty_row(&row.value) => *row = component,
                        Some(_) => {}
                        None => layout.components.push(component),
                    }
                }
                _ => {}
            }
        }
        // Some add-ons leave a row empty and name the listing that fills it.
        for row in &mut layout.components {
            let listing = match &row.value {
                HomeComponentValue::Scroller { listing, .. }
                | HomeComponentValue::MangaList { listing, .. }
                | HomeComponentValue::MangaChapterList { listing, .. } => listing.clone(),
                _ => None,
            };
            let Some(listing) = listing.filter(|_| is_empty_row(&row.value)) else { continue };
            let Ok(page) = self.listing(&listing, 1) else { continue };
            let entries = page.entries.into_iter().map(aidoku::Link::from).collect();
            row.value = match &row.value {
                HomeComponentValue::MangaList { ranking, page_size, .. } => HomeComponentValue::MangaList {
                    ranking: *ranking,
                    page_size: *page_size,
                    entries,
                    listing: Some(listing),
                },
                _ => HomeComponentValue::Scroller { entries, listing: Some(listing) },
            };
        }
        Ok(layout)
    }

    pub fn listings(&mut self) -> Result<Vec<Listing>> {
        if self.has("get_listings") {
            self.call("get_listings", (), &[])
        } else {
            Ok(self.info.listings.clone())
        }
    }

    pub fn listing(&mut self, listing: &Listing, page: i32) -> Result<MangaPageResult> {
        let listing = self.arg(listing)?;
        self.call("get_manga_list", (listing, page), &[listing])
    }

    pub fn manga_update(&mut self, manga: &Manga, details: bool, chapters: bool) -> Result<Manga> {
        let manga = self.arg(manga)?;
        self.call(
            "get_manga_update",
            (manga, i32::from(details), i32::from(chapters)),
            &[manga],
        )
    }

    pub fn pages(&mut self, manga: &Manga, chapter: &Chapter) -> Result<Vec<Page>> {
        let manga = self.arg(manga)?;
        let chapter = self.arg(chapter)?;
        self.call("get_page_list", (manga, chapter), &[manga, chapter])
    }

    pub fn page_image(&mut self, page: &Page) -> Result<(Vec<u8>, &'static str)> {
        match &page.content {
            PageContent::Image(rid) => self
                .store
                .data()
                .store
                .get(*rid)
                .and_then(StoreItem::as_image_data)
                .context("Invalid page image descriptor")?
                .bytes(),
            PageContent::Url(url, context) => {
                let request = self.image_request(url, context.as_ref())?;
                let response = self.store.data_mut().send_request(&request)?;
                self.finish_image(request, response, context.as_ref())
            }
            PageContent::Text(_) | PageContent::Zip(..) => bail!("Unsupported text or ZIP page"),
        }
    }

    fn image_request(
        &mut self,
        url: &str,
        context: Option<&aidoku::PageContext>,
    ) -> Result<NetRequest> {
        let mut request = if self.has("get_image_request") {
            let url = self.arg(&url)?;
            let context = context
                .map(|value| self.arg(value))
                .transpose()?
                .unwrap_or(-1);
            let rid = self.call("get_image_request", (url, context), &[url, context])?;
            match self.store.data_mut().store.take(rid) {
                Some(StoreItem::Request(request)) => *request,
                _ => bail!("Invalid image request descriptor"),
            }
        } else {
            NetRequest::new(HttpMethod::Get)
        };
        if request.url.is_none() {
            request.url = Some(url.parse()?);
        }
        Ok(request)
    }

    fn finish_image(
        &mut self,
        request: NetRequest,
        response: libs::NetResponse,
        context: Option<&aidoku::PageContext>,
    ) -> Result<(Vec<u8>, &'static str)> {
        if !self.has("process_page_image") {
            ensure!(
                response.status.is_success(),
                "Image request returned HTTP {}",
                response.status
            );
            return original_image(response.data);
        }
        let image = ImageData::from_response(response.data);
        let rid = self
            .store
            .data_mut()
            .store
            .store(StoreItem::ImageData(image));
        let result = (|| {
            let response = self.arg(&wire::ImageResponse {
                code: response.status.as_u16(),
                headers: header_strings(&response.headers),
                request: wire::ImageRequest {
                    url: request.url.map(Into::into),
                    headers: header_strings(&request.headers),
                },
                image: rid,
            })?;
            let context = context
                .map(|value| self.arg(value))
                .transpose()?
                .unwrap_or(-1);
            let output: Rid = self.call(
                "process_page_image",
                (response, context),
                &[response, context],
            )?;
            match self.store.data_mut().store.take(output) {
                Some(StoreItem::ImageData(image)) => image.bytes(),
                _ => bail!("Invalid processed image descriptor"),
            }
        })();
        self.store.data_mut().store.remove(rid);
        result
    }

    fn cover(&mut self, url: &str) -> Result<Vec<u8>> {
        let request = self.image_request(url, None)?;
        let response = self.store.data_mut().send_request(&request)?;
        ensure!(
            response.status.is_success(),
            "Image request returned HTTP {}",
            response.status
        );
        Ok(response.data)
    }

    pub fn download_chapter_cbz(
        &mut self,
        manga: &Manga,
        chapter: &Chapter,
        out_dir: impl AsRef<Path>,
    ) -> Result<PathBuf> {
        self.download_with_progress(manga, chapter, out_dir.as_ref(), |_, _| {})
    }
    fn download_with_progress(
        &mut self,
        manga: &Manga,
        chapter: &Chapter,
        out_dir: &Path,
        progress: impl FnMut(i32, i32),
    ) -> Result<PathBuf> {
        cbz::download(self, manga, chapter, out_dir, progress)
    }
}

fn header_strings(headers: &reqwest::header::HeaderMap) -> aidoku::HashMap<String, String> {
    headers
        .keys()
        .map(|name| {
            let values = headers
                .get_all(name)
                .iter()
                .filter_map(|v| v.to_str().ok())
                .collect::<Vec<_>>();
            (name.to_string(), values.join(", "))
        })
        .collect()
}

fn original_image(bytes: Vec<u8>) -> Result<(Vec<u8>, &'static str)> {
    let ext = match image::guess_format(&bytes)? {
        image::ImageFormat::Jpeg => "jpg",
        image::ImageFormat::Png => "png",
        image::ImageFormat::WebP => "webp",
        image::ImageFormat::Gif => "gif",
        format => bail!("Unsupported image format {format:?}"),
    };
    Ok((bytes, ext))
}

pub fn is_empty_row(value: &HomeComponentValue) -> bool {
    match value {
        HomeComponentValue::ImageScroller { links, .. } => links.is_empty(),
        HomeComponentValue::BigScroller { entries, .. } => entries.is_empty(),
        HomeComponentValue::Scroller { entries, .. } => entries.is_empty(),
        HomeComponentValue::MangaList { entries, .. } => entries.is_empty(),
        HomeComponentValue::MangaChapterList { entries, .. } => entries.is_empty(),
        HomeComponentValue::Filters(items) => items.is_empty(),
        HomeComponentValue::Links(links) => links.is_empty(),
    }
}

fn decode_result<T: DeserializeOwned>(memory: &[u8], ptr: usize) -> Result<T> {
    let bytes = memory
        .get(ptr..)
        .context("Result pointer is outside memory")?;
    let read = |offset| -> Result<i32> {
        let field = bytes
            .get(offset..offset + 4)
            .context("Truncated result header")?;
        Ok(i32::from_le_bytes(field.try_into()?))
    };
    let first = read(0)?;
    if first == -1 {
        let len = usize::try_from(read(8)?)?;
        let message = bytes
            .get(12..len)
            .context("Invalid message result length")?;
        bail!("{}", std::str::from_utf8(message)?);
    }
    let len = usize::try_from(first)?;
    let payload = bytes.get(8..len).context("Invalid result length")?;
    Ok(postcard::from_bytes(payload)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn home_combines_partial_results() {
        use aidoku::{HomeComponent, Link};
        use std::io::{Cursor, Write};

        fn encoded(payload: Vec<u8>) -> String {
            let len = i32::try_from(payload.len() + 8).unwrap().to_le_bytes();
            len.into_iter()
                .chain(len)
                .chain(payload)
                .map(|byte| format!("\\{byte:02x}"))
                .collect()
        }

        let popular = HomeComponent {
            title: Some("Popular".into()),
            ..Default::default()
        };
        let mut latest = HomeComponent {
            title: Some("Latest".into()),
            ..Default::default()
        };
        let layout = HomePartialResult::Layout(HomeLayout {
            components: vec![popular.clone(), latest.clone()],
        });
        latest.value = HomeComponentValue::Scroller {
            entries: vec![Link::from(Manga {
                key: "example".into(),
                title: "Example Manga".into(),
                ..Default::default()
            })],
            listing: None,
        };
        let component = HomePartialResult::Component(latest.clone());
        let wat = format!(
            r#"(module
                (import "env" "send_partial_result" (func $partial (param i32)))
                (memory (export "memory") 1)
                (data (i32.const 16) "{}")
                (data (i32.const 1024) "{}")
                (data (i32.const 2048) "{}")
                (func (export "start"))
                (func (export "free_result") (param i32))
                (func (export "get_home") (result i32)
                    i32.const 16 call $partial
                    i32.const 1024 call $partial
                    i32.const 2048))"#,
            encoded(postcard::to_allocvec(&layout).unwrap()),
            encoded(postcard::to_allocvec(&component).unwrap()),
            encoded(postcard::to_allocvec(&HomeLayout::default()).unwrap())
        );
        let mut aix = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let options = zip::write::SimpleFileOptions::default();
        aix.start_file("Payload/main.wasm", options).unwrap();
        aix.write_all(wat.as_bytes()).unwrap();
        aix.start_file("Payload/source.json", options).unwrap();
        aix.write_all(br#"{"info":{"id":"test","name":"Home test","version":1}}"#)
            .unwrap();

        let mut source = Source::load(aix.finish().unwrap().into_inner()).unwrap();
        let home = source.home().unwrap();
        assert_eq!(home.components, [popular, latest]);
        println!("{}", serde_json::to_string(&home.components[1]).unwrap());
    }

    #[test]
    fn decodes_result_and_message() {
        assert_eq!(
            decode_result::<u8>(&[0, 9, 0, 0, 0, 9, 0, 0, 0, 42], 1).unwrap(),
            42
        );
        let error = decode_result::<u8>(&[255, 255, 255, 255, 13, 0, 0, 0, 13, 0, 0, 0, b'x'], 0)
            .unwrap_err();
        assert_eq!(error.to_string(), "x");
        assert!(decode_result::<u8>(&[2, 0, 0, 0], 0).is_err());
    }
}

#[cfg(test)]
#[test]
fn canvas_tiles_round_trip_through_wasm_into_cbz() {
    let wat = r#"(module
        (import "canvas" "new_context" (func $context (param f32 f32) (result i32)))
        (import "canvas" "draw_image" (func $draw (param i32 i32 f32 f32 f32 f32) (result i32)))
        (import "canvas" "copy_image" (func $copy (param i32 i32 f32 f32 f32 f32 f32 f32 f32 f32) (result i32)))
        (import "canvas" "get_image" (func $image (param i32) (result i32)))
        (import "future" "unsupported" (func $stub (result i32)))
        (memory (export "memory") 1)
        (global $freed (export "freed") (mut i32) (i32.const 0))
        (func (export "free_result") (param i32) i32.const 1 global.set $freed)
        (func (export "get_page_list") (param i32 i32) (result i32) i32.const 64)
        (func (export "start")
            call $stub i32.const -1 i32.ne if unreachable end)
        (func (export "swap") (param $image_id i32) (result i32) (local $canvas i32)
            f32.const 2 f32.const 1 call $context local.set $canvas
            local.get $canvas local.get $image_id f32.const 0 f32.const 0 f32.const 2 f32.const 1 call $draw
            if unreachable end
            local.get $canvas local.get $image_id
            f32.const 1 f32.const 0 f32.const 1 f32.const 1
            f32.const 0 f32.const 0 f32.const 1 f32.const 1 call $copy
            if unreachable end
            local.get $canvas call $image))"#;
    use std::io::{Cursor, Write};
    let mut aix = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default();
    aix.start_file("Payload/main.wasm", options).unwrap();
    aix.write_all(wat.as_bytes()).unwrap();
    aix.start_file("Payload/source.json", options).unwrap();
    aix.write_all(br#"{"info":{"id":"test","name":"Canvas test","version":1}}"#)
        .unwrap();
    let mut source = Source::load(aix.finish().unwrap().into_inner()).unwrap();
    let rid = source
        .store
        .data_mut()
        .store
        .store(StoreItem::ImageData(ImageData {
            data: vec![255, 0, 0, 255, 0, 0, 255, 255],
            width: 2,
            height: 1,
            original: None,
        }));
    let swap = source
        .instance
        .get_typed_func::<i32, i32>(&source.store, "swap")
        .unwrap();
    let output = swap.call(&mut source.store, rid).unwrap();
    // Exact pixels straight from the canvas; the CBZ below is JPEG (lossy) because the page is opaque.
    let pixels = source
        .store
        .data()
        .store
        .get(output)
        .and_then(StoreItem::as_image_data)
        .unwrap()
        .data
        .clone();
    assert_eq!(pixels, [0, 0, 255, 255, 0, 0, 255, 255]);
    let (_, ext) = source
        .page_image(&Page {
            content: PageContent::Image(output),
            thumbnail: None,
            has_description: false,
            description: None,
        })
        .unwrap();
    assert_eq!(ext, "jpg");

    // Two wire-format Image pages, each with an empty thumbnail and description.
    let payload =
        postcard::to_allocvec(&(2u8, 2u8, output, 0u8, false, 0u8, 2u8, rid, 0u8, false, 0u8))
            .unwrap();
    let len = u32::try_from(payload.len() + 8).unwrap().to_le_bytes();
    let mut result = [len, len].concat();
    result.extend(payload);
    source
        .instance
        .get_memory(&source.store, "memory")
        .unwrap()
        .write(&mut source.store, 64, &result)
        .unwrap();

    let dir = std::env::temp_dir().join(format!("chika-player-cbz-test-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let cbz = source.download_chapter_cbz(
        &Manga {
            title: "A/B".into(),
            ..Default::default()
        },
        &Chapter {
            chapter_number: Some(1.0),
            ..Default::default()
        },
        &dir,
    );
    let cbz_bytes = cbz.and_then(|path| Ok(std::fs::read(path)?));
    std::fs::remove_dir_all(dir).unwrap();
    let mut zip = zip::ZipArchive::new(Cursor::new(cbz_bytes.unwrap())).unwrap();
    assert_eq!(zip.file_names().collect::<Vec<_>>().len(), 3);
    use std::io::Read;
    // Page order: 001 is the all-blue canvas output, 002 the red+blue original (JPEG blurs its colours).
    for (name, all_blue) in [("001.jpg", true), ("002.jpg", false)] {
        let mut bytes = Vec::new();
        zip.by_name(name).unwrap().read_to_end(&mut bytes).unwrap();
        let image = image::load_from_memory(&bytes).unwrap().into_rgb8();
        assert_eq!(image.dimensions(), (2, 1));
        let blue = image.pixels().all(|p| p[2] > 200 && p[0] < 60);
        assert_eq!(blue, all_blue, "{name}");
    }
    assert!(zip.by_name("ComicInfo.xml").is_ok());
    assert!(matches!(
        source
            .instance
            .get_global(&source.store, "freed")
            .unwrap()
            .get(&source.store),
        Val::I32(1)
    ));
}
