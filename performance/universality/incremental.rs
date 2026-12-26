//! Separate stress case. It does not contribute to any of the five rankings.
use std::{env, fs, hint::black_box, time::Instant};

extern "C" {
    fn updates(data: *const u8, len: usize) -> u64;
}

fn evaluate(bytes: &[u8]) -> u64 {
    // SAFETY: updates reads a borrowed byte range for the duration of this call.
    unsafe { updates(bytes.as_ptr(), bytes.len()) }
}

fn reference(bytes: &[u8]) -> u64 {
    let mut table = [0u8; 4096];
    let mut result = 0;
    for frame in bytes.chunks_exact(3) {
        let index = usize::from(frame[0]) + 256 * usize::from(frame[1] & 15);
        table[index] = frame[2];
        result += table.iter().copied().map(u64::from).sum::<u64>();
    }
    result
}

fn main() {
    let args: Vec<_> = env::args().collect();
    let data = fs::read(&args[1]).unwrap();
    let reps: usize = args[2].parse().unwrap();
    let expected = reference(&data);
    assert_eq!(evaluate(&data), expected);
    if reps == 0 {
        for n in 0..=192 {
            let input = &data[..n];
            assert_eq!(evaluate(input), reference(input));
            let constant = vec![255; n];
            assert_eq!(evaluate(&constant), reference(&constant));
        }
        let reset = [255, 255, 255, 0, 0, 254, 255, 255, 0];
        assert_eq!(evaluate(&reset), reference(&reset));
        return;
    }
    let start = Instant::now();
    for _ in 0..reps {
        assert_eq!(evaluate(black_box(&data)), expected);
    }
    println!("{}", start.elapsed().as_nanos());
}
