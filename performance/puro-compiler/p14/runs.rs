unsafe extern "C" {
    fn getchar() -> i32;
}

fn main() {
    let mut prev = -1;
    let mut count = 0usize;
    let mut saved = 0usize;
    loop {
        // SAFETY: getchar has no pointer arguments.
        let next = unsafe { getchar() };
        if next != prev {
            if count >= 3 {
                saved += count - 2;
            }
            count = 0;
        }
        if next < 0 {
            break;
        }
        count += 1;
        prev = next;
    }
    println!("{}", saved);
}
