fn axpy(a: &mut [i64], b: &[i64]) {
    for i in 0..a.len() {
        a[i] += b[i] * 3;
    }
}

fn main() {
    let mut a = Vec::new();
    let mut b = Vec::new();
    for i in 0..4096 {
        a.push(i as i64);
        b.push(1);
    }
    for _ in 0..100_000 {
        axpy(&mut a, &b);
    }
    let mut sum = 0i64;
    for value in &a {
        sum += value;
    }
    println!("{sum}");
}
