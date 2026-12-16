// Compile with --cfg fold or --cfg lookup. "compact" is the handwritten control.
use std::io::{self, Read};

fn seed() -> u64 {
    let mut b = [0];
    io::stdin().read_exact(&mut b).unwrap();
    b[0].into()
}

fn step(x: u64) -> u64 {
    (x * 1_664_525 + 1_013_904_223) & 0xffff_ffff
}

#[cfg(all(fold, not(compact)))]
fn read(rows: &[[u64; 4]]) -> u64 {
    rows.iter().fold(19, |sum, row| sum + row[1])
}

#[cfg(all(fold, not(compact)))]
fn report(rows: &[[u64; 4]]) -> u64 {
    read(rows)
}

#[cfg(fold)]
fn main() {
    let mut state = seed();
    #[cfg(not(compact))]
    let mut rows = Vec::new();
    #[cfg(compact)]
    let mut sum = 19u64;
    for _i in 0..1_048_576u64 {
        state = step(state);
        #[cfg(not(compact))]
        rows.push([_i, state, state ^ _i, _i * 3]);
        #[cfg(compact)]
        {
            sum += state;
        }
    }
    #[cfg(not(compact))]
    let sum = report(&rows);
    println!("{sum}");
}

#[cfg(lookup)]
fn main() {
    let mut state = seed();
    #[cfg(not(tuned))]
    let mut rows = Vec::new();
    #[cfg(tuned)]
    let mut rows = Vec::with_capacity(524_288);
    for x in 0..524_288u64 {
        state = step(state);
        #[cfg(not(compact))]
        rows.push([
            x,
            state,
            state ^ x,
            x * 3,
            x * 5,
            state + 11,
            state + x,
            x + 7,
        ]);
        #[cfg(compact)]
        rows.push([state, state + x]);
    }
    let mut total = 0u64;
    let mut j = 857usize;
    for _ in 0..2_097_152 {
        let next = j * 1_664_525 + 1_013_904_223;
        j = if cfg!(tuned) {
            next & 524_287
        } else {
            next % rows.len()
        };
        #[cfg(not(compact))]
        {
            total += rows[j][1] + rows[j][6];
        }
        #[cfg(compact)]
        {
            total += rows[j][0] + rows[j][1];
        }
    }
    println!("{total}");
}
