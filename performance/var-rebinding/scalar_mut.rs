fn steps(n: &mut u64) -> u32 {
    let mut s: u32 = 0;
    while *n != 1 {
        if *n % 2 == 0 { *n /= 2; } else { *n = 3 * *n + 1; }
        s += 1;
    }
    s
}

fn main() {
    let mut best = 0u32;
    let mut i = 1u64;
    while i < 3000000 {
        let mut t = i;
        let s = steps(&mut t);
        if s > best { best = s; }
        i += 1;
    }
    std::process::exit((best % 251) as i32);
}
