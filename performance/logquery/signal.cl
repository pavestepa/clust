// Filter and project integer samples. The producer order is observable
// through the prefix query, including the empty and overflow cases.
fn integrate(data: Array<(u64, u64)>): u64 {
    var total: u64 = 13;
    var index: usize = 0;
    while index < data.len() { total += data.at(index).1; index += 1; }
    return total;
}

fn digest(data: Array<(u64, u64)>): u64 {
    var bits: u64 = 7;
    var index: usize = 0;
    while index < data.len() { bits = bits ^ data.at(index).0; index += 1; }
    return bits;
}

fn main(): i32 {
    var seed: u64 = 37;
    var samples: Array<(u64, u64)> = [];
    var i: usize = 0;
    var trace: u64 = 0;
    while i < 8000000 {
        seed = seed * 6364136223846793005 + 1;
        if seed % 7 < 4 { samples.push((seed, seed * seed + 23)); }
        if i % 1000000 == 0 { trace += integrate(samples); }
        i += 1;
    }
    println(trace);
    println(samples.len());
    println(integrate(samples));
    println(digest(samples));
    return 0;
}
