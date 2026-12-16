// Eight computed fields. The two queried fields are not adjacent.
extern "C" fn getchar(): i32;
fn main(): i32 {
    var seed: u64 = 0;
    unsafe* { seed = getchar() as u64; }
    var rows: Array<(u64,u64,u64,u64,u64,u64,u64,u64)> = [];
    var i: usize = 0;
    while i < 524288 {
        seed = (seed * 1664525 + 1013904223) & 4294967295;
        let x = i as u64;
        rows.push((x,seed,seed ^ x,x * 3,x * 5,seed + 11,seed + x,x + 7));
        i += 1;
    }
    var total: u64 = 0;
    var j: usize = 857;
    i = 0;
    while i < 2097152 {
        j = (j * 1664525 + 1013904223) % rows.len();
        total += rows.at(j).1 + rows.at(j).6;
        i += 1;
    }
    println(total);
    return 0;
}
