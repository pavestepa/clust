//! Isolate continuation storage from driver allocations and the wire.
#![cfg(any(target_os = "linux", target_os = "macos"))]
use clust_runtime::{
    continuation::{BufferCompletion, IoRequest, Step},
    io::tcp::BufferedSocket,
};
use std::{
    alloc::{GlobalAlloc, Layout, System},
    cell::Cell,
    os::unix::net::UnixStream,
    rc::Rc,
    sync::Arc,
};

struct Counter;
thread_local! {
    static CALLS: Cell<usize> = const { Cell::new(0) };
    static LIVE: Cell<isize> = const { Cell::new(0) };
}

#[global_allocator]
static COUNTER: Counter = Counter;

// SAFETY: all operations use the original pointer and layout with System.
// The two constant TLS cells need no allocator and have no destructor.
unsafe impl GlobalAlloc for Counter {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let ptr = unsafe { System.alloc(layout) };
        if !ptr.is_null() {
            CALLS.set(CALLS.get() + 1);
            LIVE.set(LIVE.get() + layout.size() as isize);
        }
        ptr
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        LIVE.set(LIVE.get() - layout.size() as isize);
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn probe(compact: bool, local: bool, parts: usize) -> (usize, isize, isize) {
    let (fd, _peer) = UnixStream::pair().unwrap();
    let mut socket = BufferedSocket::new(Arc::new(fd.into()), 5120, 1024);
    let allocation = socket.output().as_ptr();
    let returned = Rc::new(Cell::new(None));
    let before = LIVE.get();
    let calls = CALLS.get();
    let mut pending = 0;
    let mut queued = 0;
    for _ in 0..1000 {
        let saved = returned.clone();
        let done = move |socket, n: std::io::Result<usize>| {
            assert_eq!(n.unwrap(), 128);
            saved.set(Some(socket));
            Step::Complete
        };
        let mut step = match (compact, local) {
            (true, true) => socket.send_local_compact(128, done),
            (true, false) => socket.send_compact(128, done),
            (false, true) => socket.send_local(128, done),
            (false, false) => socket.send(128, done),
        };
        pending = pending.max(LIVE.get() - before);
        for part in 0..parts {
            let Step::Io(IoRequest::Buffer {
                range,
                buffer,
                done,
                ..
            }) = step
            else {
                panic!("expected a pending transfer")
            };
            assert_eq!(range, part * 128 / parts..128);
            assert_eq!(buffer.as_ptr(), allocation);
            step = done(BufferCompletion {
                buffer,
                result: Ok(128 / parts),
            });
        }
        queued = queued.max(LIVE.get() - before);
        match step {
            Step::Complete if local => {}
            Step::Ready(next) if !local => assert!(matches!(next.run(), Step::Complete)),
            _ => panic!("unexpected send boundary"),
        }
        socket = returned.take().unwrap();
        assert_eq!(LIVE.get(), before);
    }
    ((CALLS.get() - calls) / 1000, pending, queued)
}

#[test]
fn one_frame_per_send_retains_the_original_storage() {
    for parts in [1, 4] {
        let base = probe(false, false, parts);
        let compact = probe(true, false, parts);
        let combined = probe(true, true, parts);
        assert_eq!(combined.0 + 2, base.0);
        assert_eq!(combined.2, 0);
        assert!(combined.1 <= base.1);
        println!("parts={parts} (allocations, pending bytes, queued bytes) base={base:?} compact={compact:?} combined={combined:?}");
        assert_eq!(compact.0 + 1, base.0);
        assert!(compact.1 <= base.1 && compact.2 <= base.2);
    }
}
