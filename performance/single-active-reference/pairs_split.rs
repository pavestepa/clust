const N: usize = 64;
#[inline]
fn bump(a: &mut i64, b: &mut i64) { *a = a.wrapping_add(*b >> 1); *b ^= *a; }
fn main() {
    let mut v = [0i64; N];
    for k in 0..N { v[k] = k as i64; }
    for n in 0..50000000usize {
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let [a, b] = v.get_disjoint_mut([i, j]).unwrap(); bump(a, b);
    }
    let mut s = 0i64;
    for r in 0..N { s ^= v[r]; }
    std::process::exit((s % 251) as i32);
}
