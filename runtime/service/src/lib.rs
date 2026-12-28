//! Point storage and bounded byte transfers for synchronous request/reply adapters.
//! This library has no socket, protocol or serialization dependencies.
#![forbid(unsafe_code)]

use std::{collections::HashMap, mem::size_of};

const PAGE: usize = 64;
const PROMOTE: usize = PAGE / 8;
const BUDGET: usize = 128 * 1024;

struct Page<T> {
    live: usize,
    slots: Option<Box<[Option<T>]>>,
}

/// Sparse entries stay hashed until a page contains enough distinct live
/// keys. Page promotion moves values without copying or dropping them.
/// The prefix budget includes directory and slot payloads, excluding the
/// fallback map and allocator bookkeeping. Empty promoted pages are reused.
pub struct PointTable<T> {
    pages: Box<[Page<T>]>,
    hash_only: bool,
    sparse: HashMap<i32, T>,
    live: usize,
}

impl<T> Default for PointTable<T> {
    fn default() -> Self {
        Self {
            pages: Box::default(),
            hash_only: false,
            sparse: HashMap::new(),
            live: 0,
        }
    }
}

impl<T> PointTable<T> {
    const PAGES: usize = BUDGET / (size_of::<Page<T>>() + PAGE * size_of::<Option<T>>());

    fn promote(&mut self, index: usize) {
        let mut slots = Vec::new();
        if slots.try_reserve_exact(PAGE).is_err() {
            return;
        }
        for offset in 0..PAGE {
            slots.push(self.sparse.remove(&((index * PAGE + offset) as i32)));
        }
        self.pages[index].slots = Some(slots.into_boxed_slice());
    }

    pub fn insert(&mut self, key: i32, value: T) -> Option<T> {
        let index = key as usize / PAGE;
        if index < Self::PAGES && self.pages.is_empty() && !self.hash_only {
            let mut directory = Vec::new();
            if directory.try_reserve_exact(Self::PAGES).is_ok() {
                directory.resize_with(Self::PAGES, || Page {
                    live: 0,
                    slots: None,
                });
                self.pages = directory.into_boxed_slice();
            } else {
                // Starting a directory later would lose the live counts of
                // keys already inserted into the fallback map.
                self.hash_only = true;
            }
        }
        let Some(page) = self.pages.get_mut(index) else {
            let old = self.sparse.insert(key, value);
            self.live += usize::from(old.is_none());
            return old;
        };
        let old = if let Some(slots) = &mut page.slots {
            slots[key as usize % PAGE].replace(value)
        } else {
            self.sparse.insert(key, value)
        };
        if old.is_none() {
            self.live += 1;
            page.live += 1;
            if page.live >= PROMOTE && page.slots.is_none() {
                self.promote(index);
            }
        }
        old
    }

    /// The borrow is tied to this exclusive access. An encoded response
    /// must own any bytes retained across the next mutation.
    pub fn get_mut(&mut self, key: i32) -> Option<&mut T> {
        let page = self.pages.get_mut(key as usize / PAGE);
        if let Some(slots) = page.and_then(|p| p.slots.as_mut()) {
            slots[key as usize % PAGE].as_mut()
        } else {
            self.sparse.get_mut(&key)
        }
    }

    pub fn remove(&mut self, key: i32) -> Option<T> {
        let page = self.pages.get_mut(key as usize / PAGE);
        let result = if let Some(p) = page {
            let entry = if let Some(slots) = &mut p.slots {
                slots[key as usize % PAGE].take()
            } else {
                self.sparse.remove(&key)
            };
            p.live -= usize::from(entry.is_some());
            entry
        } else {
            self.sparse.remove(&key)
        };
        self.live -= usize::from(result.is_some());
        result
    }

    pub fn is_empty(&self) -> bool {
        self.live == 0
    }
}

#[cfg(test)]
mod tests;

/// Frame for a SEAL-verified, synchronous byte transfer. The host owns the
/// input and both nonoverlapping output spans until the invocation returns.
/// A rejected attempt leaves scratch bytes private and publishes no length.
#[repr(C)]
pub struct BufferFrame {
    input: *const u8,
    length: usize,
    first: *mut u8,
    first_capacity: usize,
    second: *mut u8,
    second_capacity: usize,
    used: [usize; 2],
}

impl BufferFrame {
    /// The caller has already bound the SEAL contract. A buffered suffix
    /// is a cost hint only. It never grants access to the following bytes.
    #[inline]
    pub const fn prefer_direct(limits: (usize, usize), len: usize, buffered: bool) -> bool {
        len >= if buffered { limits.1 } else { limits.0 }
    }

    /// The callback invokes only the paired compiler entry point and
    /// cannot keep the frame or any addresses after it returns.
    pub fn run<T>(
        input: &[u8],
        first: &mut [u8],
        second: &mut [u8],
        invoke: impl FnOnce(*mut Self) -> T,
    ) -> Option<(T, [usize; 2])> {
        let mut frame = Self {
            input: input.as_ptr(),
            length: input.len(),
            first: first.as_mut_ptr(),
            first_capacity: first.len(),
            second: second.as_mut_ptr(),
            second_capacity: second.len(),
            used: [0; 2],
        };
        let value = invoke(&mut frame);
        let [a, b] = frame.used;
        (a <= first.len() && b <= second.len()).then_some((value, [a, b]))
    }
}
