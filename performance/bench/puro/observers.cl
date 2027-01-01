extern "C" fn getchar(): i32;

fn read_byte(): u8 {
    var ch = 0;
    unsafe* { ch = getchar(); }
    assert(ch >= 0);
    return ch as u8;
}

fn read_size(): usize {
    let high = read_byte() as usize;
    return high * 256 + (read_byte() as usize);
}

fn first(data: Array<u8>, start: usize, needle: u8): usize {
    var i = start;
    while i < data.len() {
        if data.at(i) == needle { return i; }
        i += 1;
    }
    return data.len();
}

fn occurrences(data: Array<u8>, start: usize, needle: u8): usize {
    var i = start;
    var total: usize = 0;
    while i < data.len() {
        if data.at(i) == needle { total += 1; }
        i += 1;
    }
    return total;
}

fn main(): i32 {
    let trials = read_size();
    var t: usize = 0;
    while t < trials {
        let n = read_size();
        let start = read_size();
        let needle = read_byte();
        var counts: Array<u32> = [];
        counts.reserve(256);
        while counts.len() < 256 { counts.push(0); }
        var data: Array<u8> = [];
        data.reserve(n);
        var i: usize = 0;
        while i < n {
            let item = read_byte();
            data.push(item);
            let k = item as usize;
            let value = counts.at(k) + 1;
            counts.set(k, value);
            i += 1;
        }
        println(first(data, start, needle));
        println(occurrences(data, start, needle));
        println(counts.at(needle as usize) + 0);
        t += 1;
    }
    return 0;
}
