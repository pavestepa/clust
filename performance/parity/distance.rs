unsafe extern "C" {
    fn getchar() -> i32;
}
fn main() {
    // SAFETY: getchar has no pointer arguments.
    let n: usize = match unsafe { getchar() } {
        0 => 0,
        1 => 113,
        _ => 4800,
    };
    let m = n + 17;
    let pattern: Vec<_> = (0..m).map(|i| ((i * i + 13 * i + 17) % 97) as u8).collect();
    let mut row: Vec<u32> = (0..=m as u32).collect();
    for i in 0..n {
        let c = ((i * i + i * 5 + 2) % 89) as u8;
        let mut diagonal = i as u32;
        let mut left = diagonal + 1;
        row[0] = left;
        for (up, &other) in row[1..].iter_mut().zip(&pattern) {
            left = (diagonal + u32::from(c != other)).min(left.min(*up) + 1);
            diagonal = *up;
            *up = left;
        }
    }
    println!("{}", row[m]);
}
