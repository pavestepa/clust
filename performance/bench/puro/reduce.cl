fn reduce(seed: u64): u64 {
    var values = [
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed,
        seed, seed, seed, seed, seed, seed, seed, seed
    ];
    var j: usize = 0;
    var state = seed;
    while j < 64 {
        state = (state ^ 12345) * 314159 + 17;
        values[j] = state;
        j += 1;
    }
    var total: u64 = 0;
    var i: usize = 0;
    while i < 64 {
        total += values[i];
        i += 1;
    }
    return total;
}

fn main(): i32 {
    var seed: u64 = 1;
    var n: usize = 0;
    while n < 500000 {
        seed = reduce(seed);
        n += 1;
    }
    println(seed);
    return 0;
}
