use std::io::{self, Read};

const N: usize = 1048576;

fn main() {
    let mut byte = [0];
    io::stdin().read_exact(&mut byte).unwrap();
    let mut x = u64::from(byte[0]);
    let mut data = Vec::with_capacity(N);
    for _ in 0..N {
        x = (x * 1664525 + 1013904223) % 4294967296;
        data.push(x);
    }
    let sum: u64 = (0..N).map(|i| data[(i * 13) % N]).sum();
    println!("{sum}");
    data.clear();
    x = sum % 4294967296;
    for _ in 0..N {
        x = (x * 22695477 + 1) % 4294967296;
        data.push(x);
    }
    let total: u64 = (0..N).map(|i| data[(i * 23) % N]).sum();
    println!("{total}");
}
