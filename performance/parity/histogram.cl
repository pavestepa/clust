extern "C" fn getchar(): i32;

// Histogram of the high byte of a reproducible 32-bit sample stream.
fn main(): i32 {
    var control = 0;
    unsafe* { control = getchar(); }
    let n: usize = if control == 0 { 0 } else { if control == 1 { 517 } else { 24000000 } };
    var counts: Array<u32> = [];
    counts.reserve(256);
    while counts.len() < 256 { counts.push(0); }
    var x: u64 = 1234567;
    var i: usize = 0;
    while i < n {
        x = (x * 1664525 + 1013904223) % 4294967296;
        let bin = (x / 16777216) as usize;
        let next = counts.at(bin) + 1;
        counts.set(bin, next);
        i += 1;
    }
    i = 0;
    while i < 256 { println(counts.at(i) + 0); i += 1; }
    return 0;
}
