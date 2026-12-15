unsafe extern "C" {
    fn getchar() -> i32;
}
fn main() {
    // SAFETY: getchar has no pointer arguments.
    let limit: usize = match unsafe { getchar() } {
        0 => 1,
        1 => 1009,
        _ => 16000000,
    };
    let mut marked = vec![0u8; (limit + 1) / 2];
    let mut p = 3;
    while p * p <= limit {
        if marked[p / 2] == 0 {
            for i in (p * p / 2..marked.len()).step_by(p) {
                marked[i] = 1;
            }
        }
        p += 2;
    }
    let count = usize::from(limit >= 2) + marked[1..].iter().filter(|&&b| b == 0).count();
    println!("{count}");
}
