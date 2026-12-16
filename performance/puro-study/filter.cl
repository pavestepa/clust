// One executable per storage policy. The input byte controls the selectivity.
extern "C" fn getchar(): i32;
fn main(): i32 {
    var limit: u64 = 0;
    unsafe* { limit = getchar() as u64; }
    var rows: Array<(u64,u64)> = [];
    var seed: u64 = 81;
    var i: usize = 0;
    // RESERVATION
    while i < 524288 {
        seed = (seed * 1664525 + 1013904223) & 4294967295;
        if (seed & 127) < limit {
            rows.push((seed,seed + (i as u64)));
        }
        i += 1;
    }
    var total: u64 = 0;
    i = rows.len();
    while i > 0 {
        i -= 1;
        total += rows.at(i).0 + rows.at(i).1;
    }
    println(rows.len());
    println(total);
    return 0;
}
