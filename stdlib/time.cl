pub fn sleep(milliseconds: u64): async {
    sleepMillis(milliseconds);
}

pub fn yield_now(): async {
    yieldNow();
}
