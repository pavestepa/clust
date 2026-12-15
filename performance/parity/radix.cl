extern "C" fn getchar(): i32;

fn pass(src: Array<u32>, var dst: Array<u32>, scale: u32) {
    var offsets: Array<usize> = [];
    offsets.reserve(256);
    while offsets.len() < 256 { offsets.push(0); }
    var i: usize = 0;
    while i < src.len() {
        let digit = ((src.at(i) / scale) % 256) as usize;
        let count = offsets.at(digit) + 1;
        offsets.set(digit, count);
        i += 1;
    }
    var prefix: usize = 0;
    i = 0;
    while i < 256 {
        let count = offsets.at(i) + 0;
        offsets.set(i, prefix);
        prefix += count;
        i += 1;
    }
    i = 0;
    while i < src.len() {
        let value = src.at(i) + 0;
        let digit = ((value / scale) % 256) as usize;
        let index = offsets.at(digit) + 0;
        dst.set(index, value);
        offsets.set(digit, index + 1);
        i += 1;
    }
}

fn main(): i32 {
    var control = 0;
    unsafe* { control = getchar(); }
    let n: usize = if control == 0 { 0 } else { if control == 1 { 1009 } else { 1048576 } };
    var src: Array<u32> = [];
    var dst: Array<u32> = [];
    src.reserve(n);
    dst.reserve(n);
    var x: u64 = 1234567;
    var i: usize = 0;
    while i < n {
        x = (x * 1664525 + 1013904223) % 4294967296;
        src.push(x as u32);
        dst.push(0);
        i += 1;
    }
    pass(src, dst, 1);
    pass(dst, src, 256);
    pass(src, dst, 65536);
    pass(dst, src, 16777216);
    var last: u32 = 0;
    var digest: u64 = 0;
    i = 0;
    while i < n {
        let value = src.at(i) + 0;
        assert(value >= last);
        digest += (value as u64) * ((i % 1021 + 1) as u64);
        last = value;
        i += 1;
    }
    println(digest);
    return 0;
}
