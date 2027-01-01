use core.bytes.append_zeros;
extern "C" fn getchar(): i32;

fn occurrences(data: Array<u8>, start: usize, needle: u8): usize {
    var total: usize = 0;
    var i = start;
    while i < data.len() {
        if data.at(i) == needle { total += 1; }
        i += 1;
    }
    return total;
}

// Count primes up to the supplied limit, storing only odd candidates.
fn main(): i32 {
    var control = 0;
    unsafe* { control = getchar(); }
    let limit: usize = if control == 0 { 1 } else { if control == 1 { 1009 } else { 16000000 } };
    let length = (limit + 1) / 2;
    var marked: Array<u8> = [];
    marked.reserve(length);
    append_zeros(marked, length);
    var p: usize = 3;
    while p * p <= limit {
        if marked.at(p / 2) == 0 {
            var i = (p * p) / 2;
            while i < length {
                marked.set(i, 1);
                i += p;
            }
        }
        p += 2;
    }
    let count: usize = if limit < 2 { 0 } else { 1 };
    println(count + occurrences(marked, 1, 0));
    return 0;
}
