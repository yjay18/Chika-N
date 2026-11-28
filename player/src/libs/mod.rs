// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use anyhow::{Result, anyhow};
use wasmi::{Caller, Extern, Memory};

mod defaults;
mod html;
mod net;
mod store;

pub use defaults::*;
pub use html::*;
pub use net::*;
pub use store::*;

/// A standard descriptor, used for data exchange between the runner and the source (reference id).
///
/// Valid descriptors will always be positive.
pub type Rid = i32;

/// An error code, descriptor, or result value.
///
/// Error codes are negative, while descriptors are positive.
/// A zero value indicates success.
pub type FFIResult = i32;

/// A WebAssembly pointer.
pub type Ptr = u32;

pub struct HostState {
    pub store: GlobalStore,
    pub defaults: UserDefaults,
    pub stdout: String,
    pub jar: std::sync::Arc<reqwest::cookie::Jar>,
    pub client: reqwest::blocking::Client,
    pub partial_results: Vec<Vec<u8>>,
    pub network_error: Option<String>,
    /// Set when a request ended on a Cloudflare check or block page; fails the add-on call.
    pub cloudflare: Option<String>,
    pub interval: std::time::Duration,
    pub next_request: Option<std::time::Instant>,
}

pub fn memory(env: &Caller<'_, HostState>) -> Result<Memory> {
    env.get_export("memory")
        .and_then(Extern::into_memory)
        .ok_or(anyhow!("Missing memory"))
}

pub fn write_buffer(env: &mut Caller<'_, HostState>, ptr: Ptr, bytes: &[u8]) -> Result<()> {
    memory(env)?.write(env, ptr as usize, bytes)?;
    Ok(())
}

impl HostState {
    pub fn read_bytes(&self, env: &Caller<'_, Self>, ptr: Ptr, len: u32) -> Result<Vec<u8>> {
        if len == 0 {
            return Ok(Vec::new());
        }
        let memory = memory(env)?;
        let start = ptr as usize;
        let end = start
            .checked_add(len as usize)
            .ok_or(anyhow!("Invalid memory range"))?;
        anyhow::ensure!(end <= memory.data_size(env), "Invalid memory range");
        let mut bytes = vec![0; len as usize];
        memory.read(env, start, &mut bytes)?;
        Ok(bytes)
    }
    pub fn read_string(&self, env: &Caller<'_, Self>, ptr: Ptr, len: u32) -> Result<String> {
        Ok(String::from_utf8(self.read_bytes(env, ptr, len)?)?)
    }
    pub fn read_item_bytes(&self, env: &Caller<'_, Self>, ptr: Ptr) -> Result<Vec<u8>> {
        let mut size = [0; 4];
        memory(env)?.read(env, ptr as usize, &mut size)?;
        self.read_bytes(
            env,
            ptr.checked_add(8).ok_or(anyhow!("Invalid pointer"))?,
            u32::from_le_bytes(size)
                .checked_sub(8)
                .ok_or(anyhow!("Invalid buffer size"))?,
        )
    }
    pub fn write_stdout(&mut self, text: &str) {
        if self.stdout.len() < 65536 {
            self.stdout.push_str(text);
        }
    }
}
