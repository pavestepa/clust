use std::io::{self, Read};

fn main() {
    let mut input = [0];
    io::stdin().read_exact(&mut input).unwrap();
    let mut state = u64::from(input[0]);
    let mut a = if cfg!(grow) {
        Vec::new()
    } else {
        Vec::with_capacity(300001)
    };
    for _ in 0..300001 {
        state = (state * 1664525 + 1013904223) & 4294967295;
        a.push(state);
    }
    let mut total = 0u64;
    for i in 0..300001 {
        total += a[(i * 17) % 300001];
    }
    println!("{total}");
}
