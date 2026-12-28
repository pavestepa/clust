use super::*;
use std::cell::Cell;

#[test]
fn promotion_moves_non_clone_samples_once() {
    struct Sample<'a>(&'a Cell<usize>, i32);
    impl Drop for Sample<'_> {
        fn drop(&mut self) {
            self.0.set(self.0.get() + 1);
        }
    }

    let drops = Cell::new(0);
    {
        let mut table = PointTable::default();
        for key in 0..PROMOTE as i32 - 1 {
            table.insert(key, Sample(&drops, key));
        }
        let replaced = table.insert(0, Sample(&drops, 500)).unwrap();
        assert_eq!(replaced.1, 0);
        assert!(table.pages[0].slots.is_none());
        let removed = table.remove(1).unwrap();
        table.insert(25, Sample(&drops, 25));
        assert!(table.pages[0].slots.is_none());
        table.insert(1, removed);
        assert!(table.pages[0].slots.is_some());
        assert!(table.sparse.is_empty());
        assert_eq!(drops.get(), 0);
        assert_eq!(table.get_mut(0).unwrap().1, 500);
        assert_eq!(table.get_mut(1).unwrap().1, 1);
        drop(replaced);
        assert_eq!(drops.get(), 1);
        assert_eq!(table.remove(25).unwrap().1, 25);
        assert!(table.remove(25).is_none());
        assert_eq!(drops.get(), 2);
    }
    assert_eq!(drops.get(), PROMOTE + 1);
}

#[test]
fn sparse_and_oversized_samples_do_not_allocate_slots() {
    let mut table = PointTable::default();
    for index in 0..PointTable::<usize>::PAGES {
        table.insert((index * PAGE) as i32, index);
    }
    assert!(table.pages.iter().all(|p| p.slots.is_none() && p.live == 1));
    let mut large = PointTable::default();
    large.insert(0, [7_u8; 4096]);
    assert!(large.pages.is_empty());
    assert_eq!(large.remove(0).unwrap()[55], 7);
    assert!(large.is_empty());
}

#[test]
fn point_operations_agree_with_a_map_on_both_paths() {
    let limit = (PointTable::<i32>::PAGES * PAGE) as i32;
    for hash_only in [false, true] {
        let mut table = PointTable {
            hash_only,
            ..PointTable::default()
        };
        let mut model = HashMap::new();
        let mut state = 17_u32;
        for value in 0..50_000 {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            let key = match state % 9 {
                0 => i32::MIN,
                1 => i32::MAX,
                2 => -1,
                3 => 999_999_999,
                4 => state as i32,
                5 => limit + ((state >> 8) % 128) as i32 - 64,
                _ => ((state >> 8) % 150) as i32,
            };
            match state >> 30 {
                0 => assert_eq!(table.remove(key), model.remove(&key)),
                1 => {
                    let actual = table.get_mut(key);
                    let expected = model.get_mut(&key);
                    assert_eq!(actual, expected);
                    if let (Some(a), Some(b)) = (actual, expected) {
                        *a += 1;
                        *b += 1;
                    }
                }
                _ => assert_eq!(table.insert(key, value), model.insert(key, value)),
            }
            assert_eq!(table.live, model.len());
        }
        assert_eq!(table.pages.is_empty(), hash_only);
        for (key, value) in model {
            assert_eq!(table.remove(key), Some(value));
        }
        assert!(table.is_empty());
        assert!(table.pages.iter().all(|p| p.live == 0));
    }
}

#[test]
fn direct_selection_only_uses_the_bound_minimum() {
    let limits = (384, 7);
    for (buffered, minimum) in [(false, 384), (true, 7)] {
        assert!(!BufferFrame::prefer_direct(limits, minimum - 1, buffered));
        assert!(BufferFrame::prefer_direct(limits, minimum, buffered));
        assert!(BufferFrame::prefer_direct(limits, usize::MAX, buffered));
        assert!(BufferFrame::prefer_direct((0, 0), 0, buffered));
    }
}
