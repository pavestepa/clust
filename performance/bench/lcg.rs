fn main() {
    let mut x = 12345u32;
    for _ in 0..1_000_000_000u32 {
        x = ((x as u64 * 1664525 + 1013904223) % 4294967296) as u32;
    }
    std::process::exit((x >> 24) as i32);
}
