// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use crate::{FFIResult, HostState, Ptr, Rid, libs::StoreItem};
use boa_engine::{JsString, Source};
use wasmi::Caller;

enum Result {
    // Success,
    #[allow(clippy::enum_variant_names)]
    MissingResult,
    InvalidContext,
    InvalidString,
    // InvalidHandler,
    // InvalidRequest,
    // InvalidRuleList,
    // FailedEncoding,
    // MissingCookie,
}

impl From<Result> for i32 {
    fn from(result: Result) -> Self {
        match result {
            // Result::Success => 0,
            Result::MissingResult => -1,
            Result::InvalidContext => -2,
            Result::InvalidString => -3,
            // Result::InvalidHandler => -4,
            // Result::InvalidRequest => -5,
            // Result::InvalidRuleList => -6,
            // Result::FailedEncoding => -7,
            // Result::MissingCookie => -8,
        }
    }
}

pub fn context_create(mut env: Caller<'_, HostState>) -> Rid {
    let context = boa_engine::Context::default();
    env.data_mut()
        .store
        .store(StoreItem::JsContext(Box::new(context)))
}
pub fn context_eval(env: Caller<'_, HostState>, rid: Rid, string_ptr: Ptr, len: u32) -> FFIResult {
    eval_context(env, rid, string_ptr, len, false)
}

fn eval_context(
    mut env: Caller<'_, HostState>,
    rid: Rid,
    string_ptr: Ptr,
    len: u32,
    asynchronous: bool,
) -> FFIResult {
    let Ok(string) = env.data().read_string(&env, string_ptr, len) else {
        return Result::InvalidString.into();
    };
    let Some(context) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_js_context())
    else {
        return Result::InvalidContext.into();
    };
    let src = Source::from_bytes(&string);
    let Ok(result) = context.eval(src) else {
        return Result::MissingResult.into();
    };
    let result = if asynchronous {
        use boa_engine::{builtins::promise::PromiseState, object::builtins::JsPromise};
        if let Some(promise) = result
            .as_object()
            .and_then(|object| JsPromise::from_object(object.clone()).ok())
        {
            if context.run_jobs().is_err() {
                return -1;
            }
            match promise.state() {
                PromiseState::Fulfilled(value) => value,
                _ => return -1,
            }
        } else {
            result
        }
    } else {
        result
    };
    let Some(result_string) = result
        .to_string(context)
        .ok()
        .and_then(|s| s.to_std_string().ok())
    else {
        return Result::MissingResult.into();
    };
    env.data_mut().store.store(StoreItem::String(result_string))
}
pub fn context_eval_async(env: Caller<'_, HostState>, rid: Rid, ptr: u32, len: u32) -> FFIResult {
    eval_context(env, rid, ptr, len, true)
}
pub fn context_get(
    mut env: Caller<'_, HostState>,
    rid: Rid,
    string_ptr: u32,
    len: u32,
) -> FFIResult {
    let Ok(string) = env.data().read_string(&env, string_ptr, len) else {
        return Result::InvalidString.into();
    };
    let Some(context) = env
        .data_mut()
        .store
        .get_mut(rid)
        .and_then(|item| item.as_js_context())
    else {
        return Result::InvalidContext.into();
    };
    let key: JsString = string.into();
    let Ok(result) = context.global_object().get(key, context) else {
        return Result::MissingResult.into();
    };
    let Some(result_string) = result
        .to_string(context)
        .ok()
        .and_then(|s| s.to_std_string().ok())
    else {
        return Result::MissingResult.into();
    };
    env.data_mut().store.store(StoreItem::String(result_string))
}

use serde_json::{Value, json};
use std::{
    ffi::CStr,
    sync::atomic::{AtomicU64, Ordering},
};

fn handle(env: &Caller<'_, HostState>, rid: Rid) -> Option<u64> {
    match env.data().store.get(rid)? {
        StoreItem::WebView(view) => Some(view.0),
        _ => None,
    }
}

fn command(env: &Caller<'_, HostState>, rid: Rid, name: &CStr, args: Value) -> Option<String> {
    crate::host::webview(handle(env, rid)?, name, args)
}

fn status(result: Option<String>) -> FFIResult {
    if result.is_some() { 0 } else { -1 }
}

pub fn webview_create(mut env: Caller<'_, HostState>) -> Rid {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    if crate::host::webview(id, c"create", Value::Null).is_none() {
        return -1;
    }
    env.data_mut()
        .store
        .store(StoreItem::WebView(crate::host::WebView(id)))
}

pub fn webview_set_rule_list(
    env: Caller<'_, HostState>,
    rid: Rid,
    _ptr: u32,
    _len: u32,
) -> FFIResult {
    if handle(&env, rid).is_some() { 0 } else { -4 }
}

pub fn webview_load(env: Caller<'_, HostState>, rid: Rid, request: Rid) -> FFIResult {
    let Some(StoreItem::Request(request)) = env.data().store.get(request) else {
        return -5;
    };
    let Some(url) = &request.url else { return -5 };
    let mut headers: Vec<_> = request
        .headers
        .iter()
        .filter_map(|(name, value)| Some((name.as_str(), value.to_str().ok()?)))
        .collect();
    if !request.headers.contains_key(reqwest::header::USER_AGENT) {
        headers.push(("user-agent", super::net::DEFAULT_USER_AGENT));
    }
    status(command(
        &env,
        rid,
        c"load",
        json!({
            "url": url.as_str(), "method": format!("{:?}", request.method).to_ascii_uppercase(),
            "headers": headers, "body": request.body
        }),
    ))
}

pub fn webview_load_html(
    env: Caller<'_, HostState>,
    rid: Rid,
    ptr: u32,
    len: u32,
    url_ptr: u32,
    url_len: u32,
) -> FFIResult {
    let Ok(html) = env.data().read_string(&env, ptr, len) else {
        return -3;
    };
    let url = if url_len == 0 {
        None
    } else {
        let Ok(url) = env.data().read_string(&env, url_ptr, url_len) else {
            return -3;
        };
        Some(url)
    };
    status(command(
        &env,
        rid,
        c"html",
        json!({"html": html, "url": url}),
    ))
}

pub fn webview_wait_for_load(env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    status(command(&env, rid, c"wait", Value::Null))
}

fn eval_webview(
    mut env: Caller<'_, HostState>,
    rid: Rid,
    ptr: u32,
    len: u32,
    asynchronous: bool,
) -> FFIResult {
    let Ok(script) = env.data().read_string(&env, ptr, len) else {
        return -3;
    };
    let Some(result) = command(
        &env,
        rid,
        c"eval",
        json!({"script": script, "async": asynchronous}),
    ) else {
        return -1;
    };
    env.data_mut().store.store(StoreItem::String(result))
}

pub fn webview_eval(env: Caller<'_, HostState>, rid: Rid, ptr: u32, len: u32) -> FFIResult {
    eval_webview(env, rid, ptr, len, false)
}

pub fn webview_eval_async(env: Caller<'_, HostState>, rid: Rid, ptr: u32, len: u32) -> FFIResult {
    eval_webview(env, rid, ptr, len, true)
}

pub fn webview_add_user_script(
    env: Caller<'_, HostState>,
    rid: Rid,
    ptr: u32,
    len: u32,
    end: i32,
    main: i32,
) -> FFIResult {
    let Ok(script) = env.data().read_string(&env, ptr, len) else {
        return -3;
    };
    status(command(
        &env,
        rid,
        c"script",
        json!({"script": script, "end": end != 0, "main": main != 0}),
    ))
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Cookie {
    name: String,
    value: String,
    expires_date: Option<i64>,
    domain: String,
    path: String,
    is_secure: bool,
    is_http_only: bool,
}

pub fn webview_get_cookies(mut env: Caller<'_, HostState>, rid: Rid) -> FFIResult {
    let Some(cookies) = command(&env, rid, c"cookies", Value::Null) else {
        return -4;
    };
    let Ok(cookies) = serde_json::from_str::<Vec<Cookie>>(&cookies) else {
        return -7;
    };
    env.data_mut().store.store_encoded(&cookies).unwrap_or(-7)
}

#[allow(clippy::too_many_arguments)]
pub fn webview_delete_cookie(
    env: Caller<'_, HostState>,
    rid: Rid,
    name_ptr: u32,
    name_len: u32,
    value_ptr: u32,
    value_len: u32,
    domain_ptr: u32,
    domain_len: u32,
) -> FFIResult {
    let args = if name_len == u32::MAX {
        Value::Null
    } else {
        let Ok(name) = env.data().read_string(&env, name_ptr, name_len) else {
            return -3;
        };
        let Ok(value) = env.data().read_string(&env, value_ptr, value_len) else {
            return -3;
        };
        let Ok(domain) = env.data().read_string(&env, domain_ptr, domain_len) else {
            return -3;
        };
        json!({"name": name, "value": value, "domain": domain})
    };
    status(command(&env, rid, c"deleteCookie", args))
}
