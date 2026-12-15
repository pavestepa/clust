use core.vec.{Vec};

fn main(): i32 {
    var values = Vec<u64>.new();
    var seed: u64 = 1;
    var total: u64 = 0;
    var round: usize = 0;
    while round < 2 {
        values.clear();
        var i: usize = 0;
        while i < 8388608 {
            seed = seed * 6364136223846793005 + 1;
            values.push(seed);
            i += 1;
        }
        i = 0;
        while i < values.len() {
            total += values.at((i * 257) & 8388607);
            i += 1;
        }
        round += 1;
    }
    println(total);
    return 0;
}
