unsafe extern "C" {
    fn getchar() -> i32;
}
fn main() {
    // SAFETY: getchar has no pointer arguments.
    let n: usize = match unsafe { getchar() } {
        0 => 0,
        1 => 517,
        _ => 24000000,
    };
    let mut counts = [0u32; 256];
    let mut x = 1234567u64;
    for _ in 0..n {
        x = (x * 1664525 + 1013904223) % 4294967296;
        counts[(x / 16777216) as usize] += 1;
    }
    for count in counts {
        println!("{count}");
    }
}
