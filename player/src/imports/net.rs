// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use crate::{
    FFIResult, HostState, Ptr, Rid,
    libs::{HtmlDocument, HttpMethod, ImageData, NetRequest, NetResponse, StoreItem},
};
use reqwest::header::{HeaderName, HeaderValue};
use std::{
    str::FromStr,
    time::{Duration, Instant},
};
use url::Url;
use wasmi::Caller;

const DEFAULT_USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36";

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
pub(crate) fn client() -> anyhow::Result<reqwest::blocking::Client> {
    Ok(reqwest::blocking::Client::builder()
        .cookie_store(true)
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

pub(crate) fn execute(builder: reqwest::blocking::RequestBuilder) -> anyhow::Result<NetResponse> {
    let response = builder.send()?;
    Ok(NetResponse {
        url: response.url().clone(),
        status: response.status(),
        headers: response.headers().clone(),
        data: response.bytes()?.into(),
    })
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
        execute(builder)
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
        let results = std::thread::scope(|scope| {
            let workers: Vec<_> = calls
                .into_iter()
                .map(|(rid, call, start)| {
                    (
                        rid,
                        call.and_then(|builder| {
                            Ok(std::thread::Builder::new().spawn_scoped(scope, move || {
                                std::thread::sleep(start.saturating_duration_since(Instant::now()));
                                execute(builder)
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
