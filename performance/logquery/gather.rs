// Manually select the needed column and retain indexed access.
fn main() {
    let mut values = Vec::new();
    for n in 0..1_048_576u64 {
        values.push(n * n + 17);
    }
    let mut digest = 0u64;
    let mut index = 857usize;
    for _ in 0..8_000_000 {
        index = (index * 1664525 + 1013904223) % values.len();
        digest += values[index];
    }
    println!("{digest}");
}
