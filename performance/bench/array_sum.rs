fn main() {
    let values = [3, 1, 4, 1, 5, 9, 2, 6];
    let mut total = 0i64;
    for i in 0..500_000_000usize {
        total += values[i % 8] as i64;
    }
    std::process::exit((total % 251) as i32);
}
