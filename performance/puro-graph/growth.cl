// Fixed trip count, non-power-of-two size and permuted reads.
extern "C" fn getchar(): i32;
fn main(): i32 {
    var state: u64 = 0;
    unsafe* { state = getchar() as u64; }
    var a: Array<u64> = [];
    var i: usize = 0;
    while i < 300001 {
        state = (state * 1664525 + 1013904223) & 4294967295;
        a.push(state);
        i += 1;
    }
    var total: u64 = 0;
    i = 0;
    while i < 300001 {
        total += a.at((i * 17) % 300001);
        i += 1;
    }
    println(total);
    return 0;
}
