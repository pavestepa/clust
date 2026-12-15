use std::io::{self, Read};

fn sum(data: &[u64], other: &[u64]) -> u64 {
    let mut total = 0u64;
    for i in 0..data.len() {
        total = total.wrapping_add(data[i].wrapping_mul(other[i]));
    }
    total
}

fn main() {
    let mut bytes = io::stdin().lock().bytes().map(|b| b.unwrap_or_default());
    let n = 65536 + bytes.next().unwrap_or_default() as usize;
    let mut seed = bytes.next().unwrap_or_default() as u64;
    let m = 65536 + bytes.next().unwrap_or_default() as usize;
    let mut data = Vec::new();
    let mut other = Vec::new();
    for _ in 0..n {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        data.push(seed);
    }
    for _ in 0..m {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        other.push(seed);
    }
    let mut checksum = 0u64;
    for r in 0..4096 {
        data[r] = checksum;
        checksum = checksum.wrapping_add(sum(&data, &other));
    }
    println!("{checksum}");
}
