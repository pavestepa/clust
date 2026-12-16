// Two independent windows of pseudo-random samples. The second transform
// depends on the first result and never observes the first buffer.
extern "C" fn getchar(): i32;

fn main(): i32 {
    var x: u64 = 0;
    unsafe* { x = (getchar() as u8) as u64; }
    var a: Array<u64> = [];
    var b: Array<u64> = [];
    var i: usize = 0;
    while i < 1048576 {
        x = (x * 1664525 + 1013904223) % 4294967296;
        a.push(x);
        i += 1;
    }
    var sum: u64 = 0;
    i = 0;
    while i < 1048576 {
        sum += a.at((i * 13) % 1048576);
        i += 1;
    }
    println(sum);
    x = sum % 4294967296;
    i = 0;
    while i < 1048576 {
        x = (x * 22695477 + 1) % 4294967296;
        b.push(x);
        i += 1;
    }
    var total: u64 = 0;
    i = 0;
    while i < 1048576 {
        total += b.at((i * 23) % 1048576);
        i += 1;
    }
    println(total);
    return 0;
}
