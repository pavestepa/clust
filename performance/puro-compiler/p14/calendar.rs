unsafe extern "C" {
    fn getchar() -> i32;
}

fn length(year: usize, month: usize) -> usize {
    match month {
        2 if year % 400 == 0 || (year % 4 == 0 && year % 100 != 0) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

fn main() {
    // SAFETY: getchar has no pointer arguments.
    let span = unsafe { getchar() } as usize;
    let mut weekday = 0usize;
    let mut workdays = 0usize;
    for year in 1900..1900 + span {
        for month in 1..=12 {
            for _ in 0..length(year, month) {
                if weekday < 5 {
                    workdays += 1;
                }
                weekday = (weekday + 1) % 7;
            }
        }
    }
    println!("{}", workdays);
}
