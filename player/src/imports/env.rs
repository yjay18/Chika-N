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

pub fn send_partial_result(_env: Caller<'_, HostState>, _value: i32) {
    // leaving this function unimplemented for now since the test runner doesn't use partial results
}
