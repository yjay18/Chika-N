use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::OnceLock;

type SolveChallenge =
    unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char) -> *mut c_char;
type WebViewCommand =
    unsafe extern "C" fn(*mut c_void, u64, *const c_char, *const c_char) -> *mut c_char;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ChikaHost {
    context: *mut c_void,
    solve_challenge: Option<SolveChallenge>,
    webview_command: Option<WebViewCommand>,
}

// The host owns the context and guarantees its lifetime and thread safety.
unsafe impl Send for ChikaHost {}
unsafe impl Sync for ChikaHost {}

static HOST: OnceLock<ChikaHost> = OnceLock::new();

#[unsafe(no_mangle)]
pub unsafe extern "C" fn chika_set_host(host: *const ChikaHost) {
    if let Some(host) = unsafe { host.as_ref() } {
        let _ = HOST.set(*host);
    }
}

unsafe extern "C" {
    fn free(ptr: *mut c_void);
}

fn take_string(ptr: *mut c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    let string = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .ok()
        .map(str::to_owned);
    unsafe { free(ptr.cast()) };
    string
}

pub(crate) fn solve(url: &str, user_agent: &str) -> Option<String> {
    let host = HOST.get()?;
    let url = CString::new(url).ok()?;
    let user_agent = CString::new(user_agent).ok()?;
    take_string(unsafe { host.solve_challenge?(host.context, url.as_ptr(), user_agent.as_ptr()) })
}

pub(crate) fn webview(id: u64, command: &CStr, payload: serde_json::Value) -> Option<String> {
    let host = HOST.get()?;
    let payload = CString::new(payload.to_string()).ok()?;
    take_string(unsafe {
        host.webview_command?(host.context, id, command.as_ptr(), payload.as_ptr())
    })
}

#[derive(Debug)]
pub(crate) struct WebView(pub u64);

impl Drop for WebView {
    fn drop(&mut self) {
        webview(self.0, c"destroy", serde_json::Value::Null);
    }
}
