const ROW: usize = 64;
const N: usize = 64;
#[inline]
fn mix(a: &mut [i64; ROW], b: &mut [i64; ROW]) {
    for k in 0..ROW { a[k] = a[k].wrapping_add(b[k]); b[k] ^= a[k] >> 3; }
}
fn main() {
    let mut v = [[0i64; ROW]; N];
    for r in 0..N { for c in 0..ROW { v[r][c] = (r * ROW + c) as i64; } }
    for n in 0..2000000usize {
        let i = (n * 7) % N;
        let j = (i + 1 + n % (N - 1)) % N;
        let p = v.as_mut_ptr(); unsafe { mix(&mut *p.add(i), &mut *p.add(j)); }
    }
    let mut s = 0i64;
    for r in 0..N { s ^= v[r][r]; }
    std::process::exit((s % 251) as i32);
}
