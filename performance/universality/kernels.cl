use core.bytes.{append_range, append_zeros, match_text};

// One independent batch over a dense key space. Each command observes the
// previous value, including on overwrite and delete. Zero is the missing value.
pub extern "C" fn kv(data: Array<u8>): u64 {
    var rows: Array<u8> = [];
    rows.reserve(4096);
    append_zeros(rows, 4096);
    var total: u64 = 0;
    var i: usize = 0;
    while i + 4 <= data.len() {
        let key = (data.at(i) as usize) + ((data.at(i + 1) as usize) & 15) * 256;
        let op = (data.at(i + 2) as u32) & 3;
        let old = rows.at(key) as u64;
        total += old * ((i + 1) as u64);
        if op == 0 { rows.set(key, data.at(i + 3) + 0); }
        else if op == 1 { rows.set(key, 0); }
        i += 4;
    }
    return total;
}

// The subscriber owns one of four partitions. Ignore an incomplete final frame.
fn deliver(data: Array<u8>, start: usize, n: usize): u64 {
    var body: Array<u8> = [];
    append_range(body, data, start, n);
    var total: u64 = 0;
    var j: usize = 0;
    while j < body.len() {
        total += body.at(j) as u64;
        j += 1;
    }
    return total;
}

pub extern "C" fn mq(data: Array<u8>): u64 {
    var i: usize = 0;
    var total: u64 = 0;
    while i + 2 <= data.len() {
        let n = data.at(i + 1) as usize;
        if i + 2 + n > data.len() { break; }
        if ((data.at(i) as u32) & 3) == 1 {
            total += ((i + 1) as u64) * ((n + 1) as u64) + deliver(data, i + 2, n);
        }
        i += n + 2;
    }
    return total;
}

// The build inserts the current locate and contains_error implementations here.
// LOGQUERY_FUNCTIONS

fn log_match(data: Array<u8>, offset: usize, n: usize): bool {
    var row: Array<u8> = [];
    append_range(row, data, offset, n);
    return contains_error(row);
}

pub extern "C" fn logs(data: Array<u8>): u64 {
    var start: usize = 0;
    var count: u64 = 0;
    while start < data.len() {
        let end = locate(data, start, 10);
        if log_match(data, start, end - start) { count += 1; }
        start = end + 1;
    }
    return count;
}

// Packed component columns. The position wraps around a 256-cell world.
pub extern "C" fn world(data: Array<u8>): u64 {
    let n = data.len() / 2;
    var x: Array<u8> = [];
    append_range(x, data, 0, n);
    var tick: usize = 0;
    while tick < 32 {
        var i: usize = 0;
        while i < n {
            let next = (x.at(i) as u32) + (data.at(n + i) as u32);
            x.set(i, (next & 255) as u8);
            i += 1;
        }
        tick += 1;
    }
    var j: usize = 0;
    var total: u64 = 0;
    while j < n {
        total += ((j + 1) as u64) * (x.at(j) as u64);
        j += 1;
    }
    return total;
}

fn word(data: Array<u8>, index: usize): usize {
    let p = index * 4;
    return (data.at(p) as usize) + (data.at(p + 1) as usize) * 256 +
        (data.at(p + 2) as usize) * 65536 + (data.at(p + 3) as usize) * 16777216;
}

// Queue order follows compiler/src/coli/suspension.cl. The common host checks
// the entire CSR representation before any implementation receives it.
pub extern "C" fn graph(data: Array<u8>): u64 {
    let n = word(data, 0);
    let root = word(data, 1);
    var seen: Array<u8> = [];
    seen.reserve(n);
    append_zeros(seen, n);
    var work: Array<usize> = [];
    work.reserve(n);
    work.push(root);
    seen.set(root, 1);
    var i: usize = 0;
    var total: u64 = 0;
    while i < work.len() {
        let node = work.at(i) + 0;
        total += ((i + 1) as u64) * ((node + 1) as u64);
        var j = word(data, node + 2);
        let end = word(data, node + 3);
        while j < end {
            let target = word(data, n + 3 + j);
            if seen.at(target) == 0 {
                seen.set(target, 1);
                work.push(target);
            }
            j += 1;
        }
        i += 1;
    }
    return total;
}
