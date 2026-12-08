fn collatz(mut n: u64) -> u64 {
    let mut steps = 0;
    while n != 1 {
        n = if n % 2 == 0 { n / 2 } else { 3 * n + 1 };
        steps += 1;
    }
    steps
}
fn main() {
    let mut best = 0;
    for i in 1..2000000 {
        best = best.max(collatz(i));
    }
    std::process::exit((best % 251) as i32);
}
