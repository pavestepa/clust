// Count complete runs of repeated input bytes, including the final run.
extern "C" fn getchar(): i32;

fn credit(n: usize): usize {
    if n < 3 { return 0; }
    return n - 2;
}

fn main(): i32 {
    var prev: i32 = -1;
    var count: usize = 0;
    var saved: usize = 0;
    while true {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        if next != prev {
            saved += credit(count);
            count = 0;
        }
        if next < 0 { break; }
        count += 1;
        prev = next;
    }
    println(saved);
    return 0;
}
