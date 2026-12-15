fn main() {
    let (mut seed, mut count, mut total, mut bits, mut trace) = (37u64, 0usize, 13u64, 7u64, 0u64);
    for i in 0..8_000_000 {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        if seed % 7 < 4 {
            let item = seed.wrapping_mul(seed).wrapping_add(23);
            total = total.wrapping_add(item);
            bits ^= seed;
            count += 1;
        }
        if i % 1_000_000 == 0 {
            trace = trace.wrapping_add(total);
        }
    }
    println!("{trace}\n{count}\n{total}\n{bits}");
}
