use core.result.{Result, unwrap_or, is_err, is_ok};
use core.calendar.{DateTime, Zone, parse, from_unix, load_zone};
use core.string.String;

fn civil(s: str): DateTime {
    return match parse(String.new(s)) {
        Result.Ok(d) => d,
        Result.Err(_) => { assert(false); return DateTime.new(1, 1, 1, 0, 0, 0, 0, 0); },
    };
}

fn seconds(value: DateTime): i64 { return unwrap_or(value.unix_seconds(), -999999); }

fn check(value: DateTime, expected: str) {
    match value.rfc3339() {
        Result.Ok(s) => { assert(s.equals(String.new(expected))); },
        Result.Err(_) => { assert(false); },
    };
}

fn in_zone(zone: Zone, instant: str, expected: str) {
    let value = civil(instant);
    match zone.at(seconds(value), value.nanos) {
        Result.Ok(local) => {
            check(local, expected);
            assert(seconds(local) == seconds(value));
        },
        Result.Err(_) => { assert(false); },
    };
}

fn main(): i32 {
    let epoch = civil("1970-01-01T00:00:00Z");
    assert(epoch.weekday() == 4 && seconds(epoch) == 0);
    assert(seconds(civil("1970-01-01T05:30:00+05:30")) == 0);
    assert(seconds(civil("1969-12-31T23:59:59Z")) == -1);
    check(unwrap_or(from_unix(-1, 1, 0), epoch), "1969-12-31T23:59:59.000000001Z");
    check(unwrap_or(from_unix(-62135596800, 0, 0), epoch), "0001-01-01T00:00:00Z");
    check(unwrap_or(from_unix(253402300799, 0, 0), epoch), "9999-12-31T23:59:59Z");
    check(civil("2000-02-29T04:05:06.0100-03:30"), "2000-02-29T04:05:06.01-03:30");
    assert(is_err(from_unix(9223372036854775807, 0, 0)));
    assert(is_err(parse(String.new("1900-02-29T12:00:00Z"))));
    assert(is_err(parse(String.new("2024-12-01T24:00:00Z"))));
    assert(is_err(parse(String.new("2024-01-01T00:00:00.0012345678Z"))));
    assert(is_err(parse(String.new("2024-01-01T00:00:00+00:60"))));
    assert(is_err(load_zone(String.new("../UTC"))));
    let ny = match load_zone(String.new("America/New_York")) {
        Result.Ok(zone) => zone,
        Result.Err(_) => { return 1; },
    };
    in_zone(ny, "2024-03-10T06:59:59Z", "2024-03-10T01:59:59-05:00");
    in_zone(ny, "2024-03-10T07:00:00Z", "2024-03-10T03:00:00-04:00");
    in_zone(ny, "2050-06-01T04:00:00Z", "2050-06-01T00:00:00-04:00");
    in_zone(ny, "2050-01-01T05:00:00Z", "2050-01-01T00:00:00-05:00");
    assert(is_err(ny.local(civil("2024-03-10T02:30:00Z"), false)));
    let wall = civil("2024-11-03T01:30:00Z");
    let early = unwrap_or(ny.local(wall, false), epoch);
    let late = unwrap_or(ny.local(wall, true), epoch);
    assert(seconds(late) - seconds(early) == 3600);
    check(late, "2024-11-03T01:30:00-05:00");
    let south = match load_zone(String.new("Australia/Sydney")) {
        Result.Ok(zone) => zone,
        Result.Err(_) => { return 2; },
    };
    in_zone(south, "2050-01-01T00:00:00Z", "2050-01-01T11:00:00+11:00");
    in_zone(south, "2050-07-01T00:00:00Z", "2050-07-01T10:00:00+10:00");
    assert(is_ok(south.now()));
    let nepal = match load_zone(String.new("Asia/Kathmandu")) {
        Result.Ok(zone) => zone,
        Result.Err(_) => { return 3; },
    };
    in_zone(nepal, "2020-01-01T00:00:00Z", "2020-01-01T05:45:00+05:45");
    return 0;
}
