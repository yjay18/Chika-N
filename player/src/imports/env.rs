// Adapted from aidoku-rs (MIT), Copyright (c) 2022-2025 Skittyblock.
use crate::{HostState, Ptr};
use wasmi::Caller;

pub fn abort(mut env: Caller<'_, HostState>) {
    env.data_mut().write_stdout("error: abort called.\n");
}

pub fn print(mut env: Caller<'_, HostState>, ptr: Ptr, len: u32) {
    let Ok(str) = env.data().read_string(&env, ptr, len) else {
        env.data_mut()
            .write_stdout("error: failed to read string for printing.\n");
        return;
    };
    env.data_mut().write_stdout(&str);
    env.data_mut().write_stdout("\n");
}

pub fn sleep(_env: Caller<'_, HostState>, seconds: i32) {
    std::thread::sleep(std::time::Duration::from_secs(seconds.clamp(0, 60) as u64));
}

pub fn send_partial_result(mut env: Caller<'_, HostState>, value: i32) {
    let payload = (|| {
        let ptr = usize::try_from(value).ok()?;
        let memory = crate::libs::memory(&env).ok()?;
        let bytes = memory.data(&env).get(ptr..)?;
        let len = i32::from_le_bytes(bytes.get(..4)?.try_into().ok()?);
        let len = usize::try_from(len).ok()?;
        Some(bytes.get(8..len)?.to_vec())
    })();
    if let Some(payload) = payload {
        env.data_mut().partial_results.push(payload);
    } else {
        env.data_mut()
            .write_stdout("error: invalid partial result pointer or length.\n");
    }
}
