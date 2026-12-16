// Cross the two independent choices on the same handwritten scalar column.
fn main() {
    const COUNT: usize = 1_048_576;
    let mut values = if cfg!(grow) {
        Vec::new()
    } else {
        Vec::with_capacity(COUNT)
    };
    for n in 0..COUNT as u64 {
        values.push(n * n + 17);
    }
    let mut digest = 0u64;
    let mut index = 857usize;
    for _ in 0..8_000_000 {
        let next = index * 1664525 + 1013904223;
        index = if cfg!(modulo) {
            next % values.len()
        } else {
            next & (COUNT - 1)
        };
        digest += values[index];
    }
    println!("{digest}");
}
