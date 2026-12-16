// The reducer is separated from its caller by two readonly helpers.
extern "C" fn getchar(): i32;
fn sum(rows: Array<(u64,u64,u64,u64)>): u64 {
    var total: u64 = 19;
    var i: usize = 0;
    while i < rows.len() {
        total += rows.at(i).1;
        i += 1;
    }
    return total;
}
fn read(rows: Array<(u64,u64,u64,u64)>): u64 { return sum(rows); }
fn report(rows: Array<(u64,u64,u64,u64)>): u64 { return read(rows); }

fn main(): i32 {
    var seed: u64 = 0;
    unsafe* { seed = getchar() as u64; }
    var rows: Array<(u64,u64,u64,u64)> = [];
    var i: usize = 0;
    while i < 1048576 {
        seed = (seed * 1664525 + 1013904223) & 4294967295;
        let x = i as u64;
        rows.push((x,seed,seed ^ x,x * 3));
        i += 1;
    }
    println(report(rows));
    return 0;
}
