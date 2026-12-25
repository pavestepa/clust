//! A bounded direct prefix for non-negative integer keys. Allocate only the
//! pages a caller actually touches. Outliers never grow the prefix.
use std::{collections::HashMap, mem::size_of};

const PAGE: usize = 64;
const BUDGET: usize = 128 * 1024;
type Page<T> = Box<[Option<T>]>;

pub struct Index<T> {
    pages: Vec<Option<Page<T>>>,
    sparse: HashMap<i32, T>,
    live: usize,
}

impl<T> Default for Index<T> {
    fn default() -> Self {
        Self {
            pages: Vec::new(),
            sparse: HashMap::new(),
            live: 0,
        }
    }
}

impl<T> Index<T> {
    const PAGES: usize = BUDGET / size_of::<Option<T>>() / PAGE;

    pub fn insert(&mut self, key: i32, value: T) -> Option<T> {
        let page = key as usize / PAGE;
        let old = if page < Self::PAGES {
            if page >= self.pages.len() {
                self.pages.resize_with(page + 1, || None);
            }
            let entries = self.pages[page]
                .get_or_insert_with(|| std::iter::repeat_with(|| None).take(PAGE).collect());
            entries[key as usize % PAGE].replace(value)
        } else {
            self.sparse.insert(key, value)
        };
        self.live += usize::from(old.is_none());
        old
    }

    pub fn get_mut(&mut self, key: i32) -> Option<&mut T> {
        let page = key as usize / PAGE;
        if page < Self::PAGES {
            self.pages.get_mut(page)?.as_mut()?[key as usize % PAGE].as_mut()
        } else {
            self.sparse.get_mut(&key)
        }
    }

    pub fn remove(&mut self, key: i32) -> Option<T> {
        let page = key as usize / PAGE;
        let old = if page < Self::PAGES {
            self.pages.get_mut(page)?.as_mut()?[key as usize % PAGE].take()
        } else {
            self.sparse.remove(&key)
        };
        self.live -= usize::from(old.is_some());
        old
    }

    pub fn is_empty(&self) -> bool {
        self.live == 0
    }
}

#[test]
fn matches_hash_map_on_page_edges_replacement_and_removal() {
    let edge = (Index::<String>::PAGES * PAGE) as i32;
    let keys = [
        0,
        -1,
        63,
        64,
        128,
        edge - 1,
        edge,
        edge + 1,
        i32::MAX,
        i32::MIN,
    ];
    let mut index = Index::default();
    let mut map = HashMap::new();
    for pass in 0..3 {
        for key in keys {
            assert_eq!(
                index.insert(key, pass.to_string()),
                map.insert(key, pass.to_string())
            );
            assert_eq!(index.get_mut(key), map.get_mut(&key));
            assert_eq!(index.is_empty(), map.is_empty());
        }
    }
    for key in keys.into_iter().rev() {
        assert_eq!(index.remove(key), map.remove(&key));
        assert_eq!(index.remove(key), None);
        assert_eq!(index.is_empty(), map.is_empty());
    }
    assert_eq!(index.pages.len(), Index::<String>::PAGES);
}
