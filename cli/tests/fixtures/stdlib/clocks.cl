use core.string.String;
use core.result.{Result, is_ok, is_err};
use core.time.{Duration, Instant, SystemTime, from_millis, from_secs};
use core.log.{Logger, Level};
use core.testing.Suite;

fn rounding(): bool {
    let zero = Duration.new(0);
    let small = Duration.new(1);
    let exact = Duration.new(1000000);
    let over = Duration.new(1000001);
    return zero.ceil_millis() == 0 && small.ceil_millis() == 1 &&
        exact.ceil_millis() == 1 && over.ceil_millis() == 2 && over.as_millis() == 1;
}

fn main(): i32 {
    var tests = Suite.new();
    tests.run("rounding", rounding);
    tests.check("milliseconds", is_ok(from_millis(18446744073709)));
    tests.check("overflow", is_err(from_millis(18446744073710)));
    tests.check("seconds", is_ok(from_secs(18446744073)));
    tests.check("overflow", is_err(from_secs(18446744074)));
    let one = Duration.new(1);
    let max = Duration.new(18446744073709551615);
    tests.check("ceil", max.ceil_millis() == 18446744073710);
    tests.check("add", is_err(max.checked_add(one)));
    tests.check("subtract", is_err(one.checked_sub(max)));
    match max.checked_sub(one) {
        Result.Ok(value) => { assert(value.as_nanos() == 18446744073709551614); },
        Result.Err(_) => { assert(false); },
    };
    let before = Instant.new(10);
    let after = Instant.new(11);
    assert(is_err(before.duration_since(after)));
    let early = SystemTime.new(100);
    let late = SystemTime.new(110);
    assert(is_err(early.duration_since(late)));
    match core.time.instant() {
        Result.Ok(now) => { assert(is_ok(now.elapsed())); },
        Result.Err(_) => { return 1; },
    };
    match core.time.system_time() {
        Result.Ok(now) => { assert(now.since_epoch().as_secs() > 0); },
        Result.Err(_) => { return 1; },
    };
    assert(tests.total() == 8 && tests.failed() == 0 && tests.exit_code() == 0);
    let threshold = Level.Warn;
    let logger = Logger.new(threshold);
    assert(is_ok(logger.log(Level.Debug, String.new("hidden"))));
    assert(is_ok(logger.log(Level.Warn, String.new("visible"))));
    tests.check("intentional", false);
    assert(tests.failed() == 1 && tests.exit_code() == 1);
    return 0;
}
