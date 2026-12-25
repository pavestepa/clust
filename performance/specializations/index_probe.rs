//! Exercise the same integer-key table without any networking or Todo code.
mod index;
use index::Index;
use std::{collections::HashMap, hint::black_box, time::Instant};

const KEYS: usize = 2048;
const PASSES: usize = 96;

trait Counters: Default {
    fn insert_zero(&mut self, k: i32);
    fn bump(&mut self, k: i32);
    fn take(&mut self, k: i32) -> u64;
    fn empty(&self) -> bool;
}

impl Counters for Index<u64> {
    fn insert_zero(&mut self, k: i32) {
        assert_eq!(self.insert(k, 0), None);
    }
    fn bump(&mut self, k: i32) {
        *self.get_mut(k).unwrap() += 1;
    }
    fn take(&mut self, k: i32) -> u64 {
        self.remove(k).unwrap()
    }
    fn empty(&self) -> bool {
        self.is_empty()
    }
}

impl Counters for HashMap<i32, u64> {
    fn insert_zero(&mut self, k: i32) {
        assert_eq!(self.insert(k, 0), None);
    }
    fn bump(&mut self, k: i32) {
        *self.get_mut(&k).unwrap() += 1;
    }
    fn take(&mut self, k: i32) -> u64 {
        self.remove(&k).unwrap()
    }
    fn empty(&self) -> bool {
        self.is_empty()
    }
}

fn time<T: Counters>(keys: &[i32]) -> u128 {
    let mut store = T::default();
    let start = Instant::now();
    for _ in 0..PASSES {
        for &k in black_box(keys) {
            store.insert_zero(k);
        }
        for &k in keys.iter().rev() {
            store.bump(k);
        }
        for &k in keys {
            assert_eq!(store.take(k), 1);
        }
        assert!(store.empty());
    }
    start.elapsed().as_nanos()
}

fn main() {
    println!("distribution,round,operations,hash_ns,index_ns");
    for kind in ["dense", "sparse", "mixed"] {
        let keys: Vec<i32> = (0..KEYS)
            .map(|i| {
                let k = ((i * 1447) % KEYS) as i32;
                if kind == "sparse" || (kind == "mixed" && i % 2 == 0) {
                    1_000_000 + k * 400_001
                } else {
                    k
                }
            })
            .collect();
        for r in 0..=10 {
            let hash = || time::<HashMap<i32, u64>>(&keys);
            let indexed = || time::<Index<u64>>(&keys);
            let (h, m) = if r % 2 == 0 {
                (hash(), indexed())
            } else {
                let m = indexed();
                (hash(), m)
            };
            if r > 0 {
                println!("{kind},{r},{},{h},{m}", 3 * KEYS * PASSES);
            }
        }
    }
}
