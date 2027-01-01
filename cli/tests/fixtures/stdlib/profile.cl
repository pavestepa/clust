use core.string.String;
use core.result.{Result, is_ok};
use core.json.{Value, decode, encode};

fn get(doc: Value, name: str): Value {
    return match doc.get(String.new(name)) {
        Result.Ok(v) => v,
        Result.Err(_) => { assert(false); return core.json.null_value(); },
    };
}

fn main(): async i32 {
    let before = match core.profile.snapshot() {
        Result.Ok(u) => u,
        Result.Err(_) => { return 1; },
    };
    assert(before.pid > 0 && before.peak_bytes > 0);
    let timer = match core.profile.start() {
        Result.Ok(p) => p,
        Result.Err(_) => { return 2; },
    };
    var timer;
    sleep_millis(5);
    let elapsed = match timer.lap(String.new("wait")) {
        Result.Ok(d) => d,
        Result.Err(_) => { return 3; },
    };
    assert(elapsed.as_millis() >= 4);
    assert(is_ok(timer.lap(String.new("finish"))));
    assert(timer.len() == 2);
    let report = timer.report();
    let entries = get(report, "laps");
    let items = match entries.items() {
        Result.Ok(values) => values,
        Result.Err(_) => { return 4; },
    };
    assert(items.len() == 2);
    assert(is_ok(get(items.at(0), "cpu_us").as_i64()));
    assert(is_ok(get(items.at(0), "elapsed_ns").as_i64()));
    assert(is_ok(get(items.at(0), "name").as_text()));
    assert(is_ok(decode(encode(report))));
    return 0;
}
