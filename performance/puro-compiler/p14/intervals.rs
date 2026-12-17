unsafe extern "C" {
    fn getchar() -> i32;
}

struct Window {
    start: usize,
    end: usize,
}

fn covered(windows: &[Window]) -> usize {
    let mut last = 0;
    let mut total = 0;
    for w in windows {
        if w.end > last {
            total += w.end - last.max(w.start);
            last = w.end;
        }
    }
    total
}

fn main() {
    // SAFETY: getchar has no pointer arguments.
    let seed = unsafe { getchar() } as usize;
    let mut windows = Vec::new();
    for index in 0..seed * 101 {
        let start = index * 6 + (seed + index) % 4;
        let end = start + (index * 7 + seed) % 17 + 1;
        windows.push(Window { start, end });
    }
    println!("{}", covered(&windows));
}
