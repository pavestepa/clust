unsafe extern "C" {
    fn getchar() -> i32;
}

fn pass(src: &[u32], dst: &mut [u32], scale: u32) {
    let mut offsets = [0usize; 256];
    for &value in src {
        offsets[((value / scale) % 256) as usize] += 1;
    }
    let mut prefix = 0;
    for offset in &mut offsets {
        let count = *offset;
        *offset = prefix;
        prefix += count;
    }
    for &value in src {
        let index = &mut offsets[((value / scale) % 256) as usize];
        dst[*index] = value;
        *index += 1;
    }
}

fn main() {
    // SAFETY: getchar has no pointer arguments.
    let n: usize = match unsafe { getchar() } {
        0 => 0,
        1 => 1009,
        _ => 1048576,
    };
    let mut x = 1234567u64;
    let mut src: Vec<_> = (0..n)
        .map(|_| {
            x = (x * 1664525 + 1013904223) % 4294967296;
            x as u32
        })
        .collect();
    let mut dst = vec![0; n];
    pass(&src, &mut dst, 1);
    pass(&dst, &mut src, 256);
    pass(&src, &mut dst, 65536);
    pass(&dst, &mut src, 16777216);
    let mut last = 0;
    let mut digest = 0u64;
    for (i, &value) in src.iter().enumerate() {
        assert!(value >= last);
        digest += u64::from(value) * (i % 1021 + 1) as u64;
        last = value;
    }
    println!("{digest}");
}
