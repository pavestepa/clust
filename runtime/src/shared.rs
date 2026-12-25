//! Native shared storage. Every owning MIR slot holds one strong reference.
//! Candidate evaluation happens outside the critical section.
use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc, Mutex,
};

enum Cell {
    Word(AtomicU64),
    // Keep both lanes under one lock without a separate boxed allocation.
    Pair(Mutex<[u64; 2]>),
    Record(Mutex<Box<[u64]>>),
}

impl Cell {
    fn new(words: &[u64]) -> Self {
        match words {
            [word] => Self::Word(AtomicU64::new(*word)),
            [a, b] => Self::Pair(Mutex::new([*a, *b])),
            _ => Self::Record(Mutex::new(words.into())),
        }
    }

    fn load(&self, out: &mut [u64]) {
        match self {
            Self::Word(v) => out[0] = v.load(Ordering::Acquire),
            Self::Pair(pair) => out.copy_from_slice(&*pair.lock().unwrap()),
            Self::Record(row) => out.copy_from_slice(&row.lock().unwrap()),
        }
    }

    fn commit(&self, before: &[u64], after: &[u64]) -> bool {
        match self {
            Self::Word(v) => v
                .compare_exchange(before[0], after[0], Ordering::AcqRel, Ordering::Acquire)
                .is_ok(),
            Self::Pair(pair) => {
                let mut row = pair.lock().unwrap();
                if row.as_slice() != before {
                    return false;
                }
                row.copy_from_slice(after);
                true
            }
            Self::Record(row) => {
                let mut row = row.lock().unwrap();
                if row.as_ref() != before {
                    return false;
                }
                row.copy_from_slice(after);
                true
            }
        }
    }
}

// The compiler passes aligned, initialized u64 lanes, one per scalar field.
// Handles are opaque and only the generated copy and drop glue changes ownership.
#[no_mangle]
unsafe extern "C" fn clust_shared_new_v1(words: *const u64, n: usize) -> *const Cell {
    Arc::into_raw(Arc::new(Cell::new(unsafe {
        std::slice::from_raw_parts(words, n)
    })))
}
#[no_mangle]
unsafe extern "C" fn clust_shared_load_v1(cell: *const Cell, out: *mut u64, n: usize) {
    unsafe {
        (&*cell).load(std::slice::from_raw_parts_mut(out, n));
    }
}
#[no_mangle]
unsafe extern "C" fn clust_shared_commit_v1(cell: *const Cell, words: *const u64, n: usize) -> u8 {
    let (a, b) = unsafe { std::slice::from_raw_parts(words, 2 * n) }.split_at(n);
    unsafe { (&*cell).commit(a, b) as u8 }
}
#[no_mangle]
unsafe extern "C" fn clust_shared_retain_v1(cell: *const Cell) {
    unsafe {
        Arc::increment_strong_count(cell);
    }
}
#[no_mangle]
unsafe extern "C" fn clust_shared_drop_v1(slot: *const *const Cell) {
    unsafe {
        Arc::decrement_strong_count(*slot);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_pair_updates_preserve_the_entire_new_snapshot() {
        let cell = Cell::new(&[1, 2]);
        assert!(matches!(cell, Cell::Pair(_)));
        assert!(cell.commit(&[1, 2], &[1, u64::MAX]));
        assert!(!cell.commit(&[1, 2], &[3, 4]));
        assert!(!cell.commit(&[0, u64::MAX], &[3, 4]));
        let mut out = [0; 2];
        cell.load(&mut out);
        assert_eq!(out, [1, u64::MAX]);
    }

    #[test]
    fn competing_writers_retry_whole_snapshots() {
        for n in [1, 2, 3] {
            let cell = Arc::new(Cell::new(&vec![0; n]));
            let weak = Arc::downgrade(&cell);
            std::thread::scope(|scope| {
                for _ in 0..4 {
                    let cell = cell.clone();
                    scope.spawn(move || {
                        let mut v = vec![0; n];
                        for _ in 0..1000 {
                            loop {
                                cell.load(&mut v);
                                assert_eq!(v[0], v[n - 1]);
                                if cell.commit(&v, &vec![v[0] + 1; n]) {
                                    break;
                                }
                            }
                        }
                    });
                }
            });
            let mut out = vec![0; n];
            cell.load(&mut out);
            assert_eq!(out, vec![4000; n]);
            drop(cell);
            assert!(weak.upgrade().is_none());
        }
    }
}
