// Single producer and single consumer. The platform supplies mapped kernel
// fields. Queue indices are wrapping 32-bit counters, unlike request tokens.
#[repr(C)]
struct Event {
    pub token: u64
    pub result: i32
    pub flags: u32
}

#[repr(C)]
struct Ring {
    pub sq_head: var *u32
    pub sq_tail: var *u32
    pub array: var *u32
    pub dropped: var *u32
    pub cq_head: var *u32
    pub cq_tail: var *u32
    pub overflow: var *u32
    pub events: var *Event
    pub sq_mask: u32
    pub cq_mask: u32
}

extern "C" fn clust_ring_encode(r: var *(), i: u32, op: u32, fd: i32, data: var *u8,
                                len: u32, offset: u64, token: u64);
extern "C" fn clust_ring_enter(r: var *(), count: u32): i32;

pub const CONTROL: u64 = 9223372036854775808;

fn advance(n: u32): u32 {
    if n == 4294967295 { return 0; }
    return n + 1;
}

fn distance(tail: u32, head: u32): u32 {
    if tail >= head { return tail - head; }
    return (4294967295 - head) + 1 + tail;
}

pub unsafe fn flush(ptr: var *()) {
    unsafe* {
        let r = ptr as var *Ring;
        let tail = atomic_load((*r).sq_tail, "relaxed");
        loop {
            let count = distance(tail, atomic_load((*r).sq_head, "acquire"));
            if count == 0 { break; }
            // Re-read the shared head even on EINTR and partial submission.
            // A broken live ring cannot return ownership of pending buffers.
            assert(clust_ring_enter(ptr, count) >= 0);
        }
        assert(atomic_load((*r).dropped, "acquire") == 0);
    }
}

pub unsafe fn publish(ptr: var *(), op: u32, fd: i32, data: var *u8, len: usize, offset: u64, token: u64) {
    unsafe* {
        let r = ptr as var *Ring;
        let tail = atomic_load((*r).sq_tail, "relaxed");
        if distance(tail, atomic_load((*r).sq_head, "acquire")) > (*r).sq_mask { flush(ptr); }
        let i = tail & (*r).sq_mask;
        clust_ring_encode(ptr, i, op, fd, data, len as u32, offset, token);
        *((*r).array + (i as usize)) = i;
        atomic_store((*r).sq_tail, advance(tail), "release");
    }
}

pub unsafe fn next(ptr: var *(), result: var *i32): u64 {
    unsafe* {
        let r = ptr as var *Ring;
        assert(atomic_load((*r).overflow, "acquire") == 0);
        let head = atomic_load((*r).cq_head, "relaxed");
        if head == atomic_load((*r).cq_tail, "acquire") { return 0; }
        let e = (*r).events + ((head & (*r).cq_mask) as usize);
        let token = (*e).token;
        assert(token != 0 && ((*e).flags & 2) == 0);
        *result = (*e).result;
        atomic_store((*r).cq_head, advance(head), "release");
        return token;
    }
}
