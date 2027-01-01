// The benchmark builds a second binary with this predicate set to true.
fn search_only(): bool { return false; }
use core.bytes.{append_range, append_zeros, match_text};
extern "C" fn read(fd: i32, var buf: Array<u8>): isize;

fn locate(data: Array<u8>, start: usize, byte: u8): usize {
    var i = start;
    while i < data.len() {
        if data.at(i) == byte { return i; }
        i += 1;
    }
    return data.len();
}

fn contains_error(data: Array<u8>): bool {
    var i = locate(data, 0, 69);
    while i < data.len() {
        if match_text(data, i, "ERROR") { return true; }
        i = locate(data, i + 1, 69);
    }
    return false;
}

// A value above the limit signals bad syntax or an out-of-range field.
fn decimal(data: Array<u8>, start: usize, end: usize, limit: usize): usize {
    if start >= end { return limit + 1; }
    var value: usize = 0;
    var i = start;
    while i < end {
        let c = data.at(i) as usize;
        if c < 48 || c > 57 { return limit + 1; }
        value = value * 10 + c - 48;
        if value > limit { return limit + 1; }
        i += 1;
    }
    return value;
}

fn service(data: Array<u8>): usize {
    if match_text(data, 0, "api\t") { return 0; }
    if match_text(data, 0, "web\t") { return 1; }
    if match_text(data, 0, "job\t") { return 2; }
    return 3;
}

fn add(var totals: Array<u64>, slot: usize, value: u64) {
    let next = totals.at(slot) + value;
    totals.set(slot, next);
}

fn invalid(var totals: Array<u64>): u64 {
    add(totals, 0, 1);
    return 0;
}

// A record consists of service, status, latency, byte count and opaque text.
// Return one plus the latency for alerts, preserving zero as the rejection tag.
fn record(data: Array<u8>, offset: usize, n: usize, var totals: Array<u64>): u64 {
    var row: Array<u8> = [];
    append_range(row, data, offset, n);
    if search_only() {
        if contains_error(row) { return 1; }
        return 0;
    }
    let id = service(row);
    if id > 2 || row.len() < 12 || row.at(7) != 9 { return invalid(totals); }
    let status = decimal(row, 4, 7, 599);
    let a = locate(row, 8, 9);
    if status < 100 || status > 599 || a == n { return invalid(totals); }
    let ms = decimal(row, 8, a, 999999);
    let b = locate(row, a + 1, 9);
    if ms > 999999 || b == n { return invalid(totals); }
    let size = decimal(row, a + 1, b, 99999999);
    if size > 99999999 { return invalid(totals); }

    let base = id * 8 + 1;
    add(totals, base, 1);
    add(totals, base + 1, size as u64);
    add(totals, base + 2, ms as u64);
    if status >= 500 { add(totals, base + 3, 1); }
    let bin: usize = if ms < 50 { 0 } else { if ms < 200 { 1 } else { if ms < 1000 { 2 } else { 3 } } };
    add(totals, base + 4 + bin, 1);
    if status >= 500 || ms >= 1000 { return (ms as u64) + 1; }
    return 0;
}

fn sum(values: Array<u64>): u64 {
    var total: u64 = 0;
    var i: usize = 0;
    while i < values.len() {
        total += values.at(i);
        i += 1;
    }
    return total;
}

fn fingerprint(values: Array<u64>): u64 {
    var bits: u64 = 0;
    var i: usize = 0;
    while i < values.len() {
        bits = bits ^ values.at(i);
        i += 1;
    }
    return bits;
}

fn batch(data: Array<u8>, used: usize, var pending: Array<u8>, var totals: Array<u64>) {
    var alerts: Array<u64> = [];
    var start: usize = 0;
    while start < used {
        let end = locate(data, start, 10);
        if end >= used {
            append_range(pending, data, start, used - start);
            start = used;
        } else {
            var code: u64 = 0;
            if pending.len() == 0 {
                code = record(data, start, end - start, totals);
            } else {
                append_range(pending, data, start, end - start);
                code = record(pending, 0, pending.len(), totals);
                pending.clear();
            }
            if code != 0 { alerts.push(code - 1); }
            start = end + 1;
        }
    }
    add(totals, 25, alerts.len() as u64);
    add(totals, 26, sum(alerts));
    let bits = totals.at(27) ^ fingerprint(alerts);
    totals.set(27, bits);
}

fn main(): i32 {
    var data: Array<u8> = [];
    data.reserve(262144);
    append_zeros(data, 262144);
    var pending: Array<u8> = [];
    var totals: Array<u64> = [];
    while totals.len() < 28 { totals.push(0); }
    var done = false;
    while !done {
        var count: isize = 0;
        unsafe* { count = read(0, data); }
        if count < 0 { return 2; }
        if count == 0 { done = true; }
        else { batch(data, count as usize, pending, totals); }
    }
    if pending.len() != 0 {
        let code = record(pending, 0, pending.len(), totals);
        if code != 0 {
            add(totals, 25, 1);
            add(totals, 26, code - 1);
            let bits = totals.at(27) ^ (code - 1);
            totals.set(27, bits);
        }
    }
    if search_only() { println(totals.at(25) + 0); }
    else {
        var i: usize = 0;
        while i < totals.len() { println(totals.at(i) + 0); i += 1; }
    }
    return 0;
}
