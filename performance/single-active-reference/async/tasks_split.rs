const ROW: usize = 64;
const N: usize = 64;
fn mix(a: &mut [i64; ROW], b: &mut [i64; ROW]) {
    for k in 0..ROW { a[k] = a[k].wrapping_add(b[k]); b[k] ^= a[k] >> 3; }
}
fn work(seed: i64) -> i64 {
    let mut v = [[0i64; ROW]; N];
    for r in 0..N { for c in 0..ROW { v[r][c] = (r * ROW + c) as i64 + seed; } }
    for n in 0..500000usize {
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let [a, b] = v.get_disjoint_mut([i, j]).unwrap();
        mix(a, b);
    }
    let mut s = 0i64;
    for r in 0..N { s ^= v[r][r]; }
    s
}
fn main() {
    let handles: Vec<_> = (1..=4).map(|seed| std::thread::spawn(move || work(seed))).collect();
    let s = handles.into_iter().map(|h| h.join().unwrap()).fold(0, |a, b| a ^ b);
    std::process::exit((s % 251) as i32);
}
