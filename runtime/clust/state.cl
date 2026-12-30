use crate.request.Request;
use crate.leaf_memory.release;

extern "C" fn calloc(count: usize, bytes: usize): var *u8;
extern "C" fn clust_posix_monotonic_ns_v1(out: var *u64): i32;

// Only POD records with a valid all-zero initial state use this allocator.
pub fn try_zeroed(bytes: usize): var *u8 {
    unsafe* { return calloc(1, bytes); }
}

pub fn zeroed(bytes: usize): var *u8 {
    unsafe* {
        let p = try_zeroed(bytes);
        assert((p as usize) != 0);
        return p;
    }
}

pub fn now(): u64 {
    var ns: u64 = 0;
    unsafe* { assert(clust_posix_monotonic_ns_v1(&var ns) == 0); }
    return ns;
}

#[repr(C)]
pub struct Activation {
    pub previous: var *Activation
    pub frame: var *()
    pub result: var *()
    pub entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32
    pub owned: u8
}

// A producer and the unique handle each own one right to the record.
// The parent stays alive through its final child's publication. The outcome
// follows the record at a 16-byte boundary and outlives the popped frame.
#[repr(C)]
pub struct Fiber {
    pub first: Activation
    pub nested: Activation
    pub active: var *Activation
    pub parent: var *Fiber
    pub next: var *Fiber
    pub waiter: var *Fiber
    pub output: var *()
    pub storage: var *()
    pub bytes: usize
    pub children: usize
    pub fault: var *bool
    pub failed: u8
    pub suspended: u8
    pub cancelled: u8
    pub timer_cancelled: u8
    pub consumed: u8
    pub complete: u8
    pub draining: u8
    pub discard: u8
    pub changed: var *u8
    pub phase: u32
    pub deadline: u64
    pub sequence: u64
    pub destination: var *u8
    pub completion: var *()
}

#[repr(C)]
pub struct Owner {
    pub request: Request
    pub head: var *Fiber
    pub tail: var *Fiber
    pub changed: u8
    pub heap: var *var *Fiber
    pub count: usize
    pub capacity: usize
    pub sequence: u64
    pub pool: var *()
    pub pending: usize
    pub io_enabled: u32
    pub waiting: var *()
    pub admitted: usize
    pub token: u64
    pub ring: var *()
    pub driver: var *()
}

// FIFO links are reused on each turn. In particular a yield never allocates.
pub unsafe fn enqueue(s: var *Owner, f: var *Fiber) {
    unsafe* {
        (*f).next = (0 as usize) as var *Fiber;
        let last = (*s).tail;
        if (last as usize) == 0 { (*s).head = f; }
        else { (*last).next = f; }
        (*s).tail = f;
    }
}

pub unsafe fn dequeue(s: var *Owner): var *Fiber {
    unsafe* {
        let f = (*s).head;
        if (f as usize) != 0 {
            (*s).head = (*f).next;
            if ((*s).head as usize) == 0 { (*s).tail = (0 as usize) as var *Fiber; }
        }
        return f;
    }
}

pub unsafe fn cancelled(f: var *Fiber): bool {
    unsafe* {
        var p = f;
        while (p as usize) != 0 {
            if (*p).cancelled != 0 { return true; }
            p = (*p).parent;
        }
        return false;
    }
}

pub unsafe fn cancel(f: var *Fiber) {
    unsafe* {
        if (*f).complete == 0 && (*f).cancelled == 0 {
            (*f).cancelled = 1;
            *(*f).changed = 1;
        }
    }
}

pub unsafe fn create(s: var *Owner, parent: var *Fiber, req: var *Request, owned: bool): var *Fiber {
    unsafe* {
        let header = (size_of<Fiber>() + 15) / 16 * 16;
        let bytes = (*req).delay as usize;
        assert(bytes < 9223372036854775807 - header);
        let f = zeroed(header + bytes + 1) as var *Fiber;
        (*f).parent = parent;
        (*f).bytes = bytes;
        (*f).storage = ((f as var *u8) + header) as var *();
        (*f).fault = &var (*f).failed as var *bool;
        (*f).changed = &var (*s).changed;
        let a = &var (*f).first;
        (*a).frame = (*req).child;
        (*a).entry = (*req).resume;
        (*a).owned = if owned { 1 } else { 0 };
        (*a).result = (*f).storage;
        (*f).active = a;
        return f;
    }
}

pub unsafe fn pop(f: var *Fiber) {
    unsafe* {
        let a = (*f).active;
        (*f).active = (*a).previous;
        if (*a).owned != 0 { release((*a).frame as var *u8); }
        // Only deeper levels allocate an activation. The first nested slot
        // belongs to the fiber even when the frame in that slot is owned.
        if ((*f).active as usize) != 0 && (*f).active != &var (*f).first {
            release(a as var *u8);
        }
    }
}
