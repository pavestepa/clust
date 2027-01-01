use core.option.{Option, is_none, unwrap_or, unwrap_or_else, filter};
use core.result.{Result, is_err, map_err};

fn twice(n: i32): i32 { return n * 2; }
fn even(n: i32): bool { return n % 2 == 0; }
fn fail(n: i32): i32 { assert(false); return n; }
fn never(): i32 { assert(false); return 0; }
fn default_value(): i32 { return 7; }
fn half(n: i32): Option<i32> {
    if !even(n) { return Option.None; }
    return Option.Some(n / 2);
}
fn reject(n: i32): Result<i32, i32> { return Result.Err(n); }
fn unreachable(n: i32): Result<i32, i32> { assert(false); return Result.Ok(n); }

class Resource {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { println(self.id); }
}
fn consume(item: Resource): i32 { return item.id; }

fn owned_option() {
    let owned = Option<Resource>.Some(Resource.new(17));
    assert(unwrap_or(core.option.map<Resource, i32>(owned, consume), 0) == 17);
}

fn main(): i32 {
    let absent = Option<i32>.None;
    let present = Option<i32>.Some(6);
    assert(is_none(core.option.map<i32, i32>(absent, fail)));
    assert(unwrap_or(core.option.map<i32, i32>(present, twice), 0) == 12);
    assert(unwrap_or_else(absent, default_value) == 7 && unwrap_or_else(present, never) == 6);
    assert(is_none(filter(Option<i32>.Some(3), even)));
    assert(unwrap_or(filter(present, even), 0) == 6);
    assert(unwrap_or(core.option.and_then<i32, i32>(present, half), 0) == 3);
    assert(is_none(core.option.and_then<i32, i32>(absent, half)));
    owned_option();

    assert(core.result.unwrap_or(core.result.map<i32, i32, i32>(Result<i32, i32>.Ok(5), twice), 0) == 10);
    assert(is_err(core.result.map<i32, i32, i32>(Result<i32, i32>.Err(9), fail)));
    assert(core.result.unwrap_or(map_err<i32, i32, i32>(Result<i32, i32>.Ok(5), fail), 0) == 5);
    let first = core.result.and_then<i32, i32, i32>(Result<i32, i32>.Ok(5), reject);
    let second = core.result.and_then<i32, i32, i32>(first, unreachable);
    match map_err<i32, i32, i32>(second, twice) {
        Result.Ok(_) => { assert(false); },
        Result.Err(code) => { assert(code == 10); },
    };
    assert(core.result.unwrap_or(Result<i32, i32>.Err(9), 42) == 42);
    forward_error();
    forward_value();
    return 0;
}

fn skip(n: i32): Result<i32, Resource> { assert(false); return Result.Ok(n); }

fn forward_error() {
    let owned_error = Result<i32, Resource>.Err(Resource.new(11));
    let skipped = core.result.map<i32, Resource, i32>(owned_error, fail);
    let chained = core.result.and_then<i32, Resource, i32>(skipped, skip);
    match map_err<i32, Resource, i32>(chained, consume) {
        Result.Ok(_) => { assert(false); },
        Result.Err(code) => { assert(code == 11); },
    };
}

fn forward_value() {
    let owned_value = Result<Resource, i32>.Ok(Resource.new(12));
    let unchanged = map_err<Resource, i32, i32>(owned_value, fail);
    let consumed = core.result.map<Resource, i32, i32>(unchanged, consume);
    assert(core.result.unwrap_or(consumed, 0) == 12);
}
