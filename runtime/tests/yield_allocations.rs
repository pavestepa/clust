use clust_runtime::continuation::{run, Phase, Runnable, Step};
use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

struct CountingAllocator;
static ALLOCATIONS: AtomicUsize = AtomicUsize::new(0);

#[global_allocator]
static ALLOCATOR: CountingAllocator = CountingAllocator;

unsafe impl GlobalAlloc for CountingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        ALLOCATIONS.fetch_add(1, Relaxed);
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        unsafe { System.dealloc(pointer, layout) }
    }
}

struct Frame(usize);

impl Runnable for Frame {
    fn run(mut self: Box<Self>) -> Step {
        if self.0 == 0 {
            return Step::Complete;
        }
        self.0 -= 1;
        Step::Ready(self)
    }
}

fn allocations(yields: usize) -> usize {
    let before = ALLOCATIONS.load(Relaxed);
    run([Box::new(Frame(yields)) as Phase]);
    ALLOCATIONS.load(Relaxed) - before
}

#[test]
fn additional_yields_reuse_the_frame_and_queue() {
    allocations(1);
    assert_eq!(allocations(1), allocations(65_536));
}
