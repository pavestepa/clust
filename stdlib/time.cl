pub fn sleep(milliseconds: u64): async {
    sleep_millis(milliseconds);
}

pub fn yield_now(): async {
    __yield_now();
}

use core.result.Result;

extern "C" fn clust_std_clock_v1(wall: i32): i64;

pub const OUT_OF_RANGE: i32 = -7;
pub const BACKWARDS: i32 = -14;
const MAX_NS: u64 = 18446744073709551615;

[Copy] pub struct Duration {
    nanos: u64

    new(nanos: u64) { self.nanos = nanos; }

    pub as_nanos(self): u64 { return self.nanos; }
    pub as_millis(self): u64 { return self.nanos / 1000000; }
    pub as_secs(self): u64 { return self.nanos / 1000000000; }

    pub ceil_millis(self): u64 {
        if self.nanos % 1000000 == 0 { return self.as_millis(); }
        return self.as_millis() + 1;
    }

    pub checked_add(self, other: Duration): Result<Duration, i32> {
        if other.nanos > MAX_NS - self.nanos { return Result.Err(OUT_OF_RANGE); }
        return Result.Ok(Duration.new(self.nanos + other.nanos));
    }

    pub checked_sub(self, other: Duration): Result<Duration, i32> {
        if other.nanos > self.nanos { return Result.Err(BACKWARDS); }
        return Result.Ok(Duration.new(self.nanos - other.nanos));
    }
}

pub fn from_millis(milliseconds: u64): Result<Duration, i32> {
    if milliseconds > MAX_NS / 1000000 { return Result.Err(OUT_OF_RANGE); }
    return Result.Ok(Duration.new(milliseconds * 1000000));
}

pub fn from_secs(seconds: u64): Result<Duration, i32> {
    if seconds > MAX_NS / 1000000000 { return Result.Err(OUT_OF_RANGE); }
    return Result.Ok(Duration.new(seconds * 1000000000));
}

pub fn sleep_for(duration: Duration): async {
    sleep_millis(duration.ceil_millis());
}

[Copy] pub struct Instant {
    ticks: u64

    new(ticks: u64) { self.ticks = ticks; }

    pub checked_add(self, duration: Duration): Result<Instant, i32> {
        if duration.as_nanos() > MAX_NS - self.ticks { return Result.Err(OUT_OF_RANGE); }
        return Result.Ok(Instant.new(self.ticks + duration.as_nanos()));
    }

    pub reached(self, end: Instant): bool { return self.ticks >= end.ticks; }

    pub duration_since(self, earlier: Instant): Result<Duration, i32> {
        if earlier.ticks > self.ticks { return Result.Err(BACKWARDS); }
        return Result.Ok(Duration.new(self.ticks - earlier.ticks));
    }

    pub elapsed(self): Result<Duration, i32> {
        return match instant() {
            Result.Ok(now) => now.duration_since(self),
            Result.Err(err) => Result.Err(err),
        };
    }
}

[Copy] pub struct SystemTime {
    unix_ns: u64

    new(unix_ns: u64) { self.unix_ns = unix_ns; }

    pub since_epoch(self): Duration { return Duration.new(self.unix_ns); }

    pub duration_since(self, earlier: SystemTime): Result<Duration, i32> {
        return self.since_epoch().checked_sub(earlier.since_epoch());
    }
}

pub fn instant(): Result<Instant, i32> {
    unsafe* {
        let n = clust_std_clock_v1(0);
        if n < 0 { return Result.Err(n as i32); }
        return Result.Ok(Instant.new(n as u64));
    }
}

pub fn system_time(): Result<SystemTime, i32> {
    unsafe* {
        let n = clust_std_clock_v1(1);
        if n < 0 { return Result.Err(n as i32); }
        return Result.Ok(SystemTime.new(n as u64));
    }
}
