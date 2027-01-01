pub fn sleep(milliseconds: u64): async {
    sleep_millis(milliseconds);
}

pub fn yield_now(): async {
    __yield_now();
}
