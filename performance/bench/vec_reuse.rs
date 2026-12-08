fn main() {
    let mut values = Vec::new();
    let mut seed = 1u64;
    let mut total = 0u64;
    for _ in 0..128 {
        values.clear();
        for _ in 0..65536 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            values.push(seed);
        }
        for i in 0..values.len() {
            total = total.wrapping_add(values[(i * 257) & 65535]);
        }
    }
    println!("{total}");
}
