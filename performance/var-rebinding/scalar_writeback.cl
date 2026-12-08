fn steps(var n: u64): u32 {
    var s: u32 = 0;
    while n != 1 {
        if n % 2 == 0 { n = n / 2; } else { n = 3 * n + 1; }
        s += 1;
    }
    return s;
}

fn main(): i32 {
    var best: u32 = 0;
    var i: u64 = 1;
    while i < 3000000 {
        var t = i;
        let s = steps(t);
        if s > best { best = s; }
        i += 1;
    }
    return (best % 251) as i32;
}
