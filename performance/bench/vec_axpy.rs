#[inline(never)]
fn axpy(a: &mut Vec<i64>, b: &Vec<i64>) { let n = a.len(); for i in 0..n { a[i] = a[i].wrapping_add(b[i].wrapping_mul(3)); } }
fn main() {
    let mut a: Vec<i64> = Vec::new(); let mut b: Vec<i64> = Vec::new();
    for i in 0..4096 { a.push(i as i64); b.push(1); }
    for _ in 0..100000 { axpy(&mut a, &b); }
    std::process::exit((a[7] % 100) as i32);
}
