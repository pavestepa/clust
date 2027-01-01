// Each call suspends once. Parent and child retain separate program counters.
fn pause(n: i32): async i32 {
    yield_now();
    return n + 1;
}

fn main(): async i32 {
    var n = 0;
    while n < 1000000 { n = pause(n); }
    assert(n == 1000000);
    return 0;
}
