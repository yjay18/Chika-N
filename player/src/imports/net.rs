// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use crate::{
    FFIResult, HostState, Ptr, Rid,
    libs::{HtmlDocument, HttpMethod, ImageData, NetRequest, NetResponse, StoreItem},
};
use reqwest::cookie::{CookieStore, Jar};
use reqwest::header::{HeaderName, HeaderValue};
use std::{
    collections::HashMap,
    sync::{Arc, Condvar, LazyLock, Mutex},
};
use std::{
    str::FromStr,
    time::{Duration, Instant},
};
use url::Url;
use wasmi::Caller;

// Safari, so it matches the WebKit browser that passes Cloudflare checks (cf_clearance is tied to the UA).
pub(crate) const DEFAULT_USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15";

enum Result {
    Success,
    InvalidDescriptor,
    InvalidString,
    InvalidMethod,
    InvalidUrl,
    // InvalidHtml,
    // InvalidBufferSize,
    MissingData,
    MissingResponse,
    // MissingUrl,
    RequestError,
    FailedMemoryWrite,
    NotAnImage,
}

impl From<Result> for i32 {
    fn from(result: Result) -> Self {
        match result {
            Result::Success => 0,
            Result::InvalidDescriptor => -1,
            Result::InvalidString => -2,
            Result::InvalidMethod => -3,
            Result::InvalidUrl => -4,
            // Result::InvalidHtml => -5,
            // Result::InvalidBufferSize => -6,
            Result::MissingData => -7,
            Result::MissingResponse => -8,
            // Result::MissingUrl => -9,
            Result::RequestError => -10,
            Result::FailedMemoryWrite => -11,
            Result::NotAnImage => -12,
        }
    }
}

pub fn init(mut env: Caller<'_, HostState>, method: i32) -> FFIResult {
    let method = match method {
        0 => HttpMethod::Get,
        1 => HttpMethod::Post,
        2 => HttpMethod::Put,
        3 => HttpMethod::Head,
        4 => HttpMethod::Delete,
        5 => HttpMethod::Patch,
        6 => HttpMethod::Options,
        7 => HttpMethod::Connect,
        8 => HttpMethod::Trace,
        _ => return Result::InvalidMethod.into(),
    };
    let request = NetRequest::new(method);
    env.data_mut()
        .store
        .store(StoreItem::Request(Box::new(request)))
}
pub(crate) fn client(jar: Arc<Jar>) -> anyhow::Result<reqwest::blocking::Client> {
    Ok(reqwest::blocking::Client::builder()
        .cookie_provider(jar)
        .user_agent(DEFAULT_USER_AGENT)
        .timeout(Duration::from_secs(20))
        .build()?)
}

pub(crate) fn request_builder(
    client: &reqwest::blocking::Client,
    request: &NetRequest,
) -> anyhow::Result<reqwest::blocking::RequestBuilder> {
    let url = request
        .url
        .as_ref()
        .ok_or_else(|| anyhow::anyhow!("Request has no URL"))?;
    let mut builder = client
        .request(
            match request.method {
                HttpMethod::Get => reqwest::Method::GET,
                HttpMethod::Post => reqwest::Method::POST,
                HttpMethod::Put => reqwest::Method::PUT,
                HttpMethod::Delete => reqwest::Method::DELETE,
                HttpMethod::Head => reqwest::Method::HEAD,
                HttpMethod::Patch => reqwest::Method::PATCH,
                HttpMethod::Options => reqwest::Method::OPTIONS,
                HttpMethod::Connect => reqwest::Method::CONNECT,
                HttpMethod::Trace => reqwest::Method::TRACE,
            },
            url.clone(),
        )
        .headers(request.headers.clone());
    if let Some(body) = &request.body {
        builder = builder.body(body.clone());
    }
    if let Some(timeout) = request.timeout {
        builder = builder.timeout(Duration::try_from_secs_f64(timeout)?);
    }
    Ok(builder)
}

fn execute_once(builder: reqwest::blocking::RequestBuilder) -> anyhow::Result<NetResponse> {
    read_response(builder.send()?).map_err(Into::into)
}

fn read_response(response: reqwest::blocking::Response) -> reqwest::Result<NetResponse> {
    Ok(NetResponse {
        url: response.url().clone(),
        status: response.status(),
        headers: response.headers().clone(),
        data: response.bytes()?.into(),
    })
}

fn body_text(response: &NetResponse) -> String {
    String::from_utf8_lossy(&response.data[..response.data.len().min(65536)]).to_ascii_lowercase()
}

/// A browser check a person (or WebKit) can pass. Markers, not just `server: cloudflare` + 403,
/// so an ordinary 403 from a site behind Cloudflare (hotlink protection, say) opens no window.
fn is_challenge(response: &NetResponse) -> bool {
    if response
        .headers
        .get("cf-mitigated")
        .is_some_and(|v| v.as_bytes().eq_ignore_ascii_case(b"challenge"))
    {
        return true;
    }
    let html = body_text(response);
    html.contains("challenge-platform") || html.contains("<title>just a moment")
}

/// Cloudflare's hard block ("Sorry, you have been blocked", error 1020): no browser check lifts it.
fn is_block(response: &NetResponse) -> bool {
    response.status.as_u16() == 403 && {
        let html = body_text(response);
        html.contains("you have been blocked") || html.contains("cf-error-details")
    }
}

/// What to tell the person when an add-on was handed a check or block page instead of content.
pub(crate) fn cloudflare_note(response: &NetResponse) -> Option<String> {
    let host = response.url.host_str()?;
    if is_block(response) {
        Some(format!("{host} is blocking requests from apps right now (Cloudflare)"))
    } else if is_challenge(response) {
        Some(format!(
            "{host} asked for a browser check that wasn't finished. Try again and tick the box if one appears"
        ))
    } else {
        None
    }
}

// A missing deadline means another worker is solving this host.
type SolveStatus = (Mutex<HashMap<String, Option<Instant>>>, Condvar);
static SOLVES: LazyLock<SolveStatus> =
    LazyLock::new(|| (Mutex::new(HashMap::new()), Condvar::new()));

pub(crate) fn execute(
    builder: reqwest::blocking::RequestBuilder,
    jar: &Jar,
    solve: impl FnOnce(&str, &str) -> Option<String>,
) -> anyhow::Result<NetResponse> {
    let retry = builder.try_clone();
    let response = execute_once(builder)?;
    let Some(retry) = retry.filter(|_| is_challenge(&response) && !is_block(&response)) else {
        return Ok(response);
    };
    let (client, request) = retry.build_split();
    let mut request = request?;
    let Some(host) = response.url.host_str().map(str::to_owned) else {
        return Ok(response);
    };
    let ua = request
        .headers()
        .get(reqwest::header::USER_AGENT)
        .and_then(|value| value.to_str().ok())
        .unwrap_or(DEFAULT_USER_AGENT);
    let (state, ready) = &*SOLVES;
    let mut state = state.lock().unwrap();
    while state.get(&host) == Some(&None) {
        state = ready.wait(state).unwrap();
    }
    if state
        .get(&host)
        .and_then(|entry| *entry)
        .is_some_and(|until| until > Instant::now())
    {
        return Ok(response);
    }
    state.insert(host.to_owned(), None);
    drop(state);

    let cookies = solve(response.url.as_str(), ua);
    let solved = cookies.is_some();
    let result = if let Some(cookies) = cookies {
        let secure = if response.url.scheme() == "https" {
            "; Secure"
        } else {
            ""
        };
        for cookie in cookies.split(';').map(str::trim) {
            if cookie.contains('=') && !cookie.contains(['\r', '\n']) {
                jar.add_cookie_str(&format!("{cookie}; Path=/{secure}"), &response.url);
            }
        }
        // The jar scopes redirect cookies to their destination. Merge with explicit
        // cookies only when the retry starts on the challenged origin.
        if request.url().origin() == response.url.origin()
            && let (Some(explicit), Some(stored)) = (
                request
                    .headers()
                    .get(reqwest::header::COOKIE)
                    .and_then(|v| v.to_str().ok()),
                jar.cookies(request.url())
                    .as_ref()
                    .and_then(|v| v.to_str().ok()),
            )
        {
            let names = stored
                .split("; ")
                .filter_map(|pair| pair.split_once('=').map(|(name, _)| name));
            let names: Vec<_> = names.collect();
            let merged = explicit
                .split(';')
                .map(str::trim)
                .filter(|pair| {
                    pair.split_once('=')
                        .is_some_and(|(name, _)| !names.contains(&name))
                })
                .chain(std::iter::once(stored))
                .collect::<Vec<_>>()
                .join("; ");
            if let Ok(value) = HeaderValue::from_str(&merged) {
                request.headers_mut().insert(reqwest::header::COOKIE, value);
            }
        }
        client
            .execute(request)
            .and_then(read_response)
            .map_err(anyhow::Error::from)
    } else {
        Ok(response)
    };
    let mut state = SOLVES.0.lock().unwrap();
    if !solved || result.as_ref().map_or(true, is_challenge) {
        state.insert(
            host.to_owned(),
            Some(Instant::now() + Duration::from_secs(300)),
        );
    } else {
        state.remove(&host);
    }
    ready.notify_all();
    result
}

impl HostState {
    pub(crate) fn schedule_request(&mut self) -> Instant {
        // ponytail: evenly space request starts with a sleep-based limiter.
        let now = Instant::now();
        let start = self.next_request.unwrap_or(now).max(now);
        self.next_request = start.checked_add(self.interval);
        start
    }
    pub(crate) fn send_request(&mut self, request: &NetRequest) -> anyhow::Result<NetResponse> {
        let builder = request_builder(&self.client, request)?;
        std::thread::sleep(
            self.schedule_request()
                .saturating_duration_since(Instant::now()),
        );
        let response = execute(builder, &self.jar, crate::host::solve)?;
        if let Some(note) = cloudflare_note(&response) {
            self.cloudflare = Some(note);
        }
        Ok(response)
    }
}

fn take_request(env: &mut Caller<'_, HostState>, rid: Rid) -> Option<Box<NetRequest>> {
    match env.data().store.get(rid) {
        Some(StoreItem::Request(_)) => match env.data_mut().store.take(rid) {
            Some(StoreItem::Request(request)) => Some(request),
            _ => None,
        },
        _ => None,
    }
}

fn set_response(
    env: &mut Caller<'_, HostState>,
    rid: Rid,
    result: anyhow::Result<NetResponse>,
) -> i32 {
    match result {
        Ok(response) => {
            if let Some(request) = env
                .data_mut()
                .store
                .get_mut(rid)
                .and_then(StoreItem::as_request)
            {
                request.response = Some(response);
            }
            0
        }
        Err(error) => {
            env.data_mut().network_error = Some(format!("{error:#}"));
            Result::RequestError.into()
        }
    }
}

pub fn send(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = take_request(&mut env, rid) else {
        return -1;
    };
    let result = env.data_mut().send_request(&request);
    env.data_mut()
        .store
        .restore(rid, StoreItem::Request(request));
    set_response(&mut env, rid, result)
}

pub fn send_all(mut env: Caller<'_, HostState>, rid_ptr: Ptr, len: u32) -> FFIResult {
    let Some(size) = len.checked_mul(4) else {
        return -1;
    };
    let Ok(data) = env.data().read_bytes(&env, rid_ptr, size) else {
        return -1;
    };
    let mut errors = Vec::with_capacity(data.len());
    let mut failed = false;
    // Bound simultaneous workers while retaining order and independent request errors.
    for batch in data.chunks(4 * 8) {
        let mut calls = Vec::new();
        let client = env.data().client.clone();
        for bytes in batch.chunks_exact(4) {
            let rid = i32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
            let call = match env
                .data_mut()
                .store
                .get_mut(rid)
                .and_then(StoreItem::as_request)
            {
                Some(request) => request_builder(&client, request),
                None => Err(anyhow::anyhow!("Invalid request descriptor")),
            };
            calls.push((rid, call, env.data_mut().schedule_request()));
        }
        let jar = &env.data().jar;
        let results = std::thread::scope(|scope| {
            let workers: Vec<_> = calls
                .into_iter()
                .map(|(rid, call, start)| {
                    (
                        rid,
                        call.and_then(|builder| {
                            Ok(std::thread::Builder::new().spawn_scoped(scope, move || {
                                std::thread::sleep(start.saturating_duration_since(Instant::now()));
                                execute(builder, jar, crate::host::solve)
                            })?)
                        }),
                    )
                })
                .collect();
            workers
                .into_iter()
                .map(|(rid, worker)| {
                    (
                        rid,
                        worker.and_then(|worker| {
                            worker
                                .join()
                                .map_err(|_| anyhow::anyhow!("Request worker failed"))?
                        }),
                    )
                })
                .collect::<Vec<_>>()
        });
        for (rid, response) in results {
            if let Some(note) = response.as_ref().ok().and_then(cloudflare_note) {
                env.data_mut().cloudflare = Some(note);
            }
            let code = set_response(&mut env, rid, response);
            failed |= code < 0;
            errors.extend_from_slice(&code.to_le_bytes());
        }
    }
    if crate::libs::write_buffer(&mut env, rid_ptr, &errors).is_err() {
        Result::FailedMemoryWrite.into()
    } else if failed {
        Result::RequestError.into()
    } else {
        0
    }
}

pub fn set_url(mut env: Caller<'_, HostState>, rid: Rid, ptr: Ptr, len: u32) -> FFIResult {
    let Ok(string) = env.data().read_string(&env, ptr, len) else {
        return Result::InvalidString.into();
    };
    let Ok(url) = Url::parse(&string) else {
        return Result::InvalidUrl.into();
    };
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    request.url = Some(url);
    Result::Success.into()
}
pub fn set_header(
    mut env: Caller<'_, HostState>,
    rid: Rid,
    key_ptr: Ptr,
    key_len: u32,
    val_ptr: Ptr,
    val_len: u32,
) -> i32 {
    let Ok(key) = env.data().read_string(&env, key_ptr, key_len) else {
        return Result::InvalidString.into();
    };
    let Ok(val) = env.data().read_string(&env, val_ptr, val_len) else {
        return Result::InvalidString.into();
    };
    let Ok(name) = HeaderName::from_str(&key) else {
        return Result::InvalidString.into();
    };
    let Ok(value) = HeaderValue::from_str(&val) else {
        return Result::InvalidString.into();
    };
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    request.headers.insert(name, value);
    Result::Success.into()
}
pub fn set_body(mut env: Caller<'_, HostState>, rid: Rid, ptr: Ptr, len: u32) -> FFIResult {
    let Ok(body) = env.data().read_bytes(&env, ptr, len) else {
        return Result::InvalidString.into();
    };
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    request.body = Some(body);
    Result::Success.into()
}
pub fn set_timeout(mut env: Caller<'_, HostState>, rid: Rid, value: f64) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    request.timeout = Some(value);
    Result::Success.into()
}

pub fn data_len(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let len = response.data.len();
    request.response = Some(response);
    len as i32
}
pub fn read_data(mut env: Caller<'_, HostState>, rid: Rid, buffer: Ptr, size: u32) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let data = response.data.clone();
    request.response = Some(response);

    if size as usize <= data.len() {
        let data = data.into_iter().take(size as usize).collect::<Vec<_>>();
        if crate::libs::write_buffer(&mut env, buffer, &data).is_err() {
            Result::FailedMemoryWrite.into()
        } else {
            Result::Success.into()
        }
    } else {
        Result::FailedMemoryWrite.into()
    }
}
pub fn get_image(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let data = response.data.clone();
    request.response = Some(response);

    let Ok(image) = ImageData::decode(data) else {
        return Result::NotAnImage.into();
    };
    env.data_mut().store.store(StoreItem::ImageData(image))
}
pub fn get_status_code(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let status = response.status;
    request.response = Some(response);
    status.as_u16() as i32
}
pub fn get_url(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let url = response.url.as_str().into();
    request.response = Some(response);
    env.data_mut().store.store(StoreItem::String(url))
}
pub fn get_header(
    mut env: Caller<'_, HostState>,
    rid: Rid,
    key_ptr: Ptr,
    key_len: u32,
) -> FFIResult {
    let Ok(key) = env.data().read_string(&env, key_ptr, key_len) else {
        return Result::InvalidString.into();
    };
    let Ok(name) = HeaderName::from_str(&key) else {
        return Result::InvalidString.into();
    };
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let headers = response.headers.clone();
    request.response = Some(response);

    let value = headers
        .get_all(&name)
        .iter()
        .map(|value| value.as_bytes())
        .filter_map(|bytes| String::from_utf8(bytes.to_vec()).ok())
        .collect::<Vec<String>>()
        .join(", ");
    if value.is_empty() {
        return Result::MissingData.into();
    };
    env.data_mut().store.store(StoreItem::String(value))
}
pub fn html(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(request) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_request())
    else {
        return Result::InvalidDescriptor.into();
    };
    let Some(response) = request.response.take() else {
        return Result::MissingResponse.into();
    };
    let document = std::str::from_utf8(&response.data)
        .map(|text| HtmlDocument::parse(text, Some(response.url.as_str())));
    request.response = Some(response);
    let Ok(document) = document else {
        return Result::InvalidString.into();
    };
    env.data_mut()
        .store
        .store(StoreItem::HtmlDocument(document))
}

pub fn set_rate_limit(mut env: Caller<'_, HostState>, permits: i32, period: i32, unit: i32) {
    let factor = match unit {
        0 => 1.0,
        1 => 60.0,
        2 => 3600.0,
        _ => return,
    };
    let state = env.data_mut();
    state.interval = if permits > 0 && period > 0 {
        Duration::from_secs_f64((f64::from(period) * factor / f64::from(permits)).min(60.0))
    } else {
        Duration::ZERO
    };
    state.next_request = None;
}

#[cfg(test)]
mod challenge_tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    #[test]
    fn detects_challenge_markers() {
        let mut response = NetResponse {
            url: Url::parse("https://example.test/").unwrap(),
            status: reqwest::StatusCode::OK,
            headers: Default::default(),
            data: b"<title>Manga</title>".to_vec(),
        };
        assert!(!is_challenge(&response));
        response.data = b"<title>Just a moment...</title>".to_vec();
        assert!(is_challenge(&response));
        response.data = b"/cdn-cgi/challenge-platform/".to_vec();
        assert!(is_challenge(&response));
        response.data.clear();
        response
            .headers
            .insert("cf-mitigated", HeaderValue::from_static("challenge"));
        assert!(is_challenge(&response));
        response.headers.clear();
        response
            .headers
            .insert("server", HeaderValue::from_static("cloudflare"));
        assert!(!is_challenge(&response));
        response.status = reqwest::StatusCode::SERVICE_UNAVAILABLE;
        assert!(!is_challenge(&response), "a bare 503 behind Cloudflare is not a check");
        response.status = reqwest::StatusCode::FORBIDDEN;
        response.data = b"<h1>Sorry, you have been blocked</h1>".to_vec();
        assert!(is_block(&response) && !is_challenge(&response));
        assert!(cloudflare_note(&response).unwrap().contains("blocking"));
    }

    #[test]
    fn retries_with_browser_cookies_and_effective_user_agent() {
        let address = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/reader", address.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            for _ in 0..2 {
                let (mut socket, _) = address.accept().unwrap();
                socket
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                let headers = BufReader::new(&mut socket)
                    .lines()
                    .map(|line| line.unwrap().to_ascii_lowercase())
                    .take_while(|line| !line.is_empty())
                    .collect::<Vec<_>>();
                assert!(headers.iter().any(|line| line == "user-agent: addon-agent"));
                let response = if headers
                    .iter()
                    .any(|line| line == "cookie: existing=1; cf_clearance=passed")
                {
                    "200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK"
                } else {
                    "403 Forbidden\r\ncf-mitigated: challenge\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                };
                write!(socket, "HTTP/1.1 {response}").unwrap();
            }
        });
        let jar = Arc::new(Jar::default());
        let client = reqwest::blocking::Client::builder()
            .no_proxy()
            .cookie_provider(jar.clone())
            .timeout(Duration::from_secs(5))
            .build()
            .unwrap();
        let builder = client
            .get(&url)
            .header("user-agent", "addon-agent")
            .header("cookie", "existing=1");
        let response = execute(builder, &jar, |address, agent| {
            assert_eq!(address, url);
            assert_eq!(agent, "addon-agent");
            Some("cf_clearance=passed".into())
        })
        .unwrap();
        assert_eq!(response.status, reqwest::StatusCode::OK);
        server.join().unwrap();
    }
}
