use crate::Source;
use anyhow::{Context, Result, anyhow};
use serde::Serialize;
use std::{
    ffi::{CStr, CString, c_char, c_void},
    panic::{AssertUnwindSafe, catch_unwind},
    path::Path,
    ptr,
    sync::mpsc,
};

type Job = Box<dyn FnOnce(&mut Source) + Send>;

// Boa contexts are thread-affine. Keep Source on its owning thread and serialize calls there.
pub struct ChikaSource(mpsc::Sender<Job>);

fn guarded<T>(f: impl FnOnce() -> Result<T>) -> Result<T> {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| Err(anyhow!("The add-on player panicked")))
}

fn boundary<T>(error: *mut *mut c_char, f: impl FnOnce() -> Result<*mut T>) -> *mut T {
    match guarded(f) {
        Ok(value) => value,
        Err(failure) => {
            if !error.is_null() {
                let message = format!("{failure:#}").replace('\0', "�");
                unsafe { *error = CString::new(message).unwrap().into_raw() };
            }
            ptr::null_mut()
        }
    }
}

fn input(value: *const c_char) -> Result<String> {
    anyhow::ensure!(!value.is_null(), "Missing required string");
    Ok(unsafe { CStr::from_ptr(value) }.to_str()?.to_owned())
}

fn string(value: String) -> Result<*mut c_char> {
    Ok(CString::new(value)?.into_raw())
}

fn json(value: impl Serialize) -> Result<String> {
    Ok(serde_json::to_string(&value)?)
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_store_build(
    input_json: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || string(json(crate::store::build(&input(input_json)?)?)?))
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_anilist_lookup(
    cache_path: *const c_char,
    titles_json: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let path = input(cache_path)?;
        let titles: Vec<String> = serde_json::from_str(&input(titles_json)?)?;
        string(json(crate::anilist::lookup(Path::new(&path), &titles)?)?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_store_match(
    names_json: *const c_char,
    page_json: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        string(json(crate::store::match_page(&input(names_json)?, &input(page_json)?)?)?)
    })
}

fn call<T: Send + 'static>(
    source: *mut ChikaSource,
    f: impl FnOnce(&mut Source) -> Result<T> + Send + 'static,
) -> Result<T> {
    let source = unsafe { source.as_ref() }.context("Missing add-on handle")?;
    let (reply, result) = mpsc::sync_channel(1);
    source
        .0
        .send(Box::new(move |source| {
            let _ = reply.send(guarded(|| f(source)));
        }))
        .map_err(|_| anyhow!("Add-on worker stopped"))?;
    result.recv()?
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_open(
    path: *const c_char,
    error: *mut *mut c_char,
) -> *mut ChikaSource {
    chika_source_open_with_settings(path, ptr::null(), error)
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_open_with_settings(
    path: *const c_char,
    values: *const c_char,
    error: *mut *mut c_char,
) -> *mut ChikaSource {
    boundary(error, || {
        let path = input(path)?;
        let values = if values.is_null() {
            Default::default()
        } else {
            serde_json::from_str(&input(values)?)?
        };
        let (jobs, queue) = mpsc::channel::<Job>();
        let (ready, result) = mpsc::sync_channel(1);
        std::thread::Builder::new()
            .name("chika-source".into())
            .spawn(move || {
                match guarded(|| Source::load_with_settings(&std::fs::read(path)?, values)) {
                    Ok(mut source) => {
                        if ready.send(Ok(())).is_ok() {
                            for job in queue {
                                job(&mut source);
                            }
                        }
                    }
                    Err(error) => {
                        let _ = ready.send(Err(error));
                    }
                }
            })?;
        result.recv()??;
        Ok(Box::into_raw(Box::new(ChikaSource(jobs))))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_free(source: *mut ChikaSource) {
    let _ = catch_unwind(|| {
        if !source.is_null() {
            unsafe { drop(Box::from_raw(source)) };
        }
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_info(
    source: *mut ChikaSource,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        string(call(source, |source| {
            let listings = source.listings()?;
            let info = source.info();
            json(serde_json::json!({
                "id": info.id, "name": info.name, "version": info.version, "url": info.url,
                "languages": info.languages, "content_rating": info.content_rating,
                "listings": listings, "exports": source.exports()
            }))
        })?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_search(
    source: *mut ChikaSource,
    query: *const c_char,
    page: i32,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let query = if query.is_null() {
            String::new()
        } else {
            input(query)?
        };
        string(call(source, move |source| {
            json(source.search(&query, page)?)
        })?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_listing(
    source: *mut ChikaSource,
    listing: *const c_char,
    page: i32,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let listing = serde_json::from_str(&input(listing)?)?;
        string(call(source, move |source| {
            json(source.listing(&listing, page)?)
        })?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_home(
    source: *mut ChikaSource,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        string(call(source, |source| json(source.home()?))?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_manga(
    source: *mut ChikaSource,
    manga: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let manga = serde_json::from_str(&input(manga)?)?;
        string(call(source, move |source| {
            json(source.manga_update(&manga, true, true)?)
        })?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_image(
    source: *mut ChikaSource,
    url: *const c_char,
    len: *mut usize,
    error: *mut *mut c_char,
) -> *mut u8 {
    boundary(error, || {
        anyhow::ensure!(!len.is_null(), "Missing image length output");
        unsafe { *len = 0 };
        let url = input(url)?;
        let bytes = call(source, move |source| source.cover(&url))?.into_boxed_slice();
        unsafe { *len = bytes.len() };
        Ok(Box::into_raw(bytes).cast())
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_download(
    source: *mut ChikaSource,
    manga: *const c_char,
    chapter: *const c_char,
    out: *const c_char,
    progress: Option<extern "C" fn(*mut c_void, i32, i32)>,
    ctx: *mut c_void,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let manga = serde_json::from_str(&input(manga)?)?;
        let chapter = serde_json::from_str(&input(chapter)?)?;
        let out = input(out)?;
        let ctx = ctx as usize;
        string(call(source, move |source| {
            let path = source.download_with_progress(
                &manga,
                &chapter,
                Path::new(&out),
                |done, total| {
                    if let Some(progress) = progress {
                        progress(ctx as *mut c_void, done, total);
                    }
                },
            )?;
            Ok(path.to_str().context("Non-UTF-8 output path")?.to_owned())
        })?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_bytes_free(bytes: *mut u8, len: usize) {
    let _ = catch_unwind(|| {
        if !bytes.is_null() {
            unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(bytes, len))) };
        }
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_string_free(value: *mut c_char) {
    let _ = catch_unwind(|| {
        if !value.is_null() {
            unsafe { drop(CString::from_raw(value)) };
        }
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_settings(
    source: *mut ChikaSource,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        string(json(call(source, move |source| Ok(source.settings()))?)?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_set_setting(
    source: *mut ChikaSource,
    key: *const c_char,
    value: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let key = input(key)?;
        let value = input(value)?;
        string(json(call(source, move |source| {
            source.set_setting(&key, serde_json::from_str(&value)?)
        })?)?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_notify(
    source: *mut ChikaSource,
    notification: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let notification = input(notification)?;
        string(json(call(source, move |source| {
            source.notify_setting(&notification)
        })?)?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_web_login(
    source: *mut ChikaSource,
    key: *const c_char,
    cookies: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let key = input(key)?;
        let cookies = input(cookies)?;
        string(json(call(source, move |source| {
            source.web_login(&key, serde_json::from_str(&cookies)?)
        })?)?)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn chika_source_basic_login(
    source: *mut ChikaSource,
    key: *const c_char,
    username: *const c_char,
    password: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    boundary(error, || {
        let key = input(key)?;
        let username = input(username)?;
        let password = input(password)?;
        string(json(call(source, move |source| {
            source.basic_login(&key, &username, &password)
        })?)?)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Chapter, Manga, MangaPageResult, Viewer};

    #[test]
    fn json_and_error_contract() {
        let fixture = MangaPageResult {
            entries: vec![Manga {
                key: "m".into(),
                title: "Sample".into(),
                viewer: Viewer::RightToLeft,
                chapters: Some(vec![Chapter {
                    key: "c".into(),
                    chapter_number: Some(1.5),
                    ..Default::default()
                }]),
                ..Default::default()
            }],
            has_next_page: true,
        };
        fn segment(value: &impl Serialize) -> String {
            let payload = postcard::to_allocvec(value).unwrap();
            let len = u32::try_from(payload.len() + 8).unwrap().to_le_bytes();
            len.into_iter()
                .chain(len)
                .chain(payload)
                .map(|byte| format!("\\{byte:02x}"))
                .collect()
        }
        let wat = format!(
            r#"(module
                (memory (export "memory") 1)
                (func (export "start"))
                (func (export "free_result") (param i32))
                (func (export "get_search_manga_list") (param i32 i32 i32) (result i32) i32.const 64)
                (func (export "get_manga_update") (param i32 i32 i32) (result i32) i32.const 4096)
                (data (i32.const 64) "{}")
                (data (i32.const 4096) "{}"))"#,
            segment(&fixture),
            segment(&fixture.entries[0]),
        );
        use std::io::{Cursor, Write};
        let mut aix = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let options = zip::write::SimpleFileOptions::default();
        aix.start_file("Payload/main.wasm", options).unwrap();
        aix.write_all(wat.as_bytes()).unwrap();
        aix.start_file("Payload/source.json", options).unwrap();
        aix.write_all(br#"{"info":{"id":"test","name":"FFI test","version":1}}"#)
            .unwrap();
        let aix_path = std::env::temp_dir().join(format!("chika-ffi-{}.aix", std::process::id()));
        std::fs::write(&aix_path, aix.finish().unwrap().into_inner()).unwrap();
        let path = CString::new(aix_path.to_str().unwrap()).unwrap();
        let mut error = ptr::null_mut();
        let source = chika_source_open(path.as_ptr(), &mut error);
        std::fs::remove_file(aix_path).unwrap();
        assert!(!source.is_null(), "{:?}", unsafe { error.as_ref() });

        let output = chika_source_search(source, ptr::null(), 1, &mut error);
        assert!(!output.is_null());
        let data = unsafe { CStr::from_ptr(output) }.to_str().unwrap();
        println!("{data}");
        let decoded: MangaPageResult = serde_json::from_str(data).unwrap();
        assert!(decoded.has_next_page);
        assert_eq!(decoded.entries[0].viewer, Viewer::RightToLeft);
        chika_string_free(output);

        let manga_json = CString::new(json(&decoded.entries[0]).unwrap()).unwrap();
        let output = chika_source_manga(source, manga_json.as_ptr(), &mut error);
        assert!(!output.is_null());
        let manga: Manga =
            serde_json::from_slice(unsafe { CStr::from_ptr(output) }.to_bytes()).unwrap();
        assert_eq!(manga, fixture.entries[0]);
        chika_string_free(output);
        chika_source_free(source);

        assert!(chika_source_search(ptr::null_mut(), ptr::null(), 1, &mut error).is_null());
        assert_eq!(
            unsafe { CStr::from_ptr(error) }.to_str().unwrap(),
            "Missing add-on handle"
        );
        chika_string_free(error);
    }
}
