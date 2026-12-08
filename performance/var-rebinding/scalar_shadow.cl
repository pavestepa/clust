fn steps(n: u64): u32 {
    var m = n;
    var s: u32 = 0;
    while m != 1 {
        if m % 2 == 0 { m = m / 2; } else { m = 3 * m + 1; }
        s += 1;
    }
    return s;
}

fn main(): i32 {
    var best: u32 = 0;
    var i: u64 = 1;
    while i < 3000000 {
        let s = steps(i);
        if s > best { best = s; }
        i += 1;
    }
    return (best % 251) as i32;
}
