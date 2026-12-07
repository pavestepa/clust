fn compute(value: i32): async i32 {
    sleepMillis(1);
    yieldNow();
    return value * 2;
}

fn main(): async i32 {
    let first = compute(10);
    let second = compute(11);
    assert(first + second == 42);
    return 0;
}
