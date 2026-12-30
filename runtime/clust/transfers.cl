// Request.child points to this descriptor only during submission. A read
// destination and the i64 result slot stay pinned through terminal delivery.
use crate.state.{Owner, Fiber, cancelled, enqueue, zeroed};
use crate.request.{Request, Transfer};
use crate.leaf_memory.{copy, release};

extern "C" fn clust_lease(fd: i32): i32;
extern "C" fn close(fd: i32): i32;
extern "C" fn clust_driver_watch(d: var *(), fd: i32, writing: u32, token: u64): i32;
extern "C" fn clust_driver_unwatch(d: var *(), fd: i32, writing: u32);
extern "C" fn clust_driver_event(d: var *()): u64;
extern "C" fn clust_would_block(code: i64): i32;
extern "C" fn clust_busy(): i32;
extern "C" fn clust_invalid(): i32;
extern "C" fn clust_transfer(op: u32, fd: i32, data: var *u8, length: usize, offset: u64): i64;

// Only the descriptor lease, private bytes and offset enter a file worker.
#[repr(C)]
struct Packet {
    pub op: u32
    pub fd: i32
    pub offset: u64
    pub length: usize
    pub result: i64
}

#[repr(C)]
struct Wait {
    pub next: var *Wait
    pub token: u64
    pub fiber: var *Fiber
    pub packet: var *Packet
    pub writing: u32
    pub cancelling: u32
    pub terminal: u32
    pub acknowledged: u32
}

unsafe fn execute(p: var *Packet): i64 {
    unsafe* {
        let data = (p as var *u8) + size_of<Packet>();
        return clust_transfer((*p).op, (*p).fd, data, (*p).length, (*p).offset);
    }
}

pub extern "C" fn clust_file_work(data: var *(), fault: var *bool, result: var *(), out: var *Request): u32 {
    unsafe* {
        let p = data as var *Packet;
        (*p).result = execute(p);
        return 0;
    }
}

pub unsafe fn complete(s: var *Owner, f: var *Fiber, packet: var *()) {
    unsafe* {
        let p = packet as var *Packet;
        let n = (*p).result;
        if cancelled(f) {
            if (*p).op == 6 && n >= 0 { close(n as i32); }
        } else {
            if ((*p).op == 0 || (*p).op == 2) && n > 0 {
                assert((n as usize) <= (*p).length);
                copy((*f).destination, (p as *u8) + size_of<Packet>(), n as usize);
            }
            *((*f).output as var *i64) = n;
        }
        close((*p).fd);
        release(p as var *u8);
        (*s).admitted = (*s).admitted - 1;
        (*f).phase = 0;
        enqueue(s, f);
    }
}

unsafe fn reject(s: var *Owner, f: var *Fiber, code: i32) {
    unsafe* {
        *((*f).output as var *i64) = code as i64;
        enqueue(s, f);
    }
}

// Return true only for a file packet that must go to the blocking pool.
pub unsafe fn begin(s: var *Owner, f: var *Fiber, req: var *Request): bool {
    unsafe* {
        let desc = (*req).child as *Transfer;
        (*f).output = (*req).result;
        if cancelled(f) { enqueue(s, f); return false; }
        if (*s).admitted >= 256 { reject(s, f, clust_busy()); return false; }
        let op = (*desc).op;
        let n = (*desc).length;
        if op > 7 || n > 4096 || (op >= 4 && n != 0) || (n != 0 && ((*desc).data as usize) == 0) ||
            ((op == 2 || op == 3) && (*desc).offset > 9223372036854775807) {
            reject(s, f, clust_invalid());
            return false;
        }
        if (op == 0 || op == 1) && n == 0 {
            *((*f).output as var *i64) = 0;
            enqueue(s, f);
            return false;
        }
        // The frame still owns both spans on this synchronous attempt.
        // Only a blocked operation needs an independent lease and snapshot.
        if ((*s).ring as usize) == 0 && (op == 0 || op == 1) {
            let code = clust_transfer(op, (*desc).fd, (*desc).data, n, 0);
            if clust_would_block(code) == 0 {
                *((*f).output as var *i64) = code;
                enqueue(s, f);
                return false;
            }
        }
        let fd = clust_lease((*desc).fd);
        if fd < 0 { reject(s, f, fd); return false; }
        (*s).admitted = (*s).admitted + 1;
        let extra = if op == 7 { 16 as usize } else { n };
        let p = zeroed(size_of<Packet>() + extra) as var *Packet;
        (*p).op = op;
        (*p).fd = fd;
        (*p).length = n;
        (*p).offset = (*desc).offset;
        (*f).destination = (*desc).data;
        if op == 1 || op == 3 {
            copy((p as var *u8) + size_of<Packet>(), (*desc).data as *u8, n);
        }
        if ((*s).ring as usize) != 0 {
            (*s).token = (*s).token + 1;
            assert((*s).token < crate.ring.CONTROL);
            let pending = zeroed(size_of<Wait>()) as var *Wait;
            (*pending).next = (*s).waiting as var *Wait;
            (*pending).token = (*s).token;
            (*pending).fiber = f;
            (*pending).packet = p;
            (*s).waiting = pending as var *();
            crate.ring.publish((*s).ring, op, fd, (p as var *u8) + size_of<Packet>(),
                               n, (*p).offset, (*s).token);
            return false;
        }
        if op == 2 || op == 3 {
            (*req).resume = clust_file_work;
            (*req).child = p as var *();
            return true;
        }
        if op == 6 || op == 7 {
            (*p).result = execute(p);
            if clust_would_block((*p).result) == 0 {
                complete(s, f, p as var *());
                return false;
            }
            // After EINPROGRESS consult SO_ERROR exactly once on readiness.
            if op == 7 { (*p).op = 8; }
        }
        (*s).token = (*s).token + 1;
        let writing: u32 = if op == 1 || op == 5 || op == 7 { 1 } else { 0 };
        let status = clust_driver_watch((*s).driver, fd, writing, (*s).token);
        if status != 0 {
            (*p).result = status as i64;
            complete(s, f, p as var *());
            return false;
        }
        let w = zeroed(size_of<Wait>()) as var *Wait;
        (*w).next = (*s).waiting as var *Wait;
        (*w).token = (*s).token;
        (*w).fiber = f;
        (*w).packet = p;
        (*w).writing = writing;
        (*s).waiting = w as var *();
        return false;
    }
}

// A stale event cannot select a recycled descriptor. Remove the registration
// before closing its lease. Cancellation never touches another task's request.
unsafe fn resolve(s: var *Owner, token: u64, error: i32) {
    unsafe* {
        var w = (*s).waiting as var *Wait;
        var prev = (0 as usize) as var *Wait;
        while (w as usize) != 0 {
            let next = (*w).next;
            let f = (*w).fiber;
            let p = (*w).packet;
            let stop = cancelled(f);
            if stop || error < 0 || (*w).token == token {
                if error < 0 { (*p).result = error as i64; }
                else if !stop { (*p).result = execute(p); }
                if stop || error < 0 || clust_would_block((*p).result) == 0 {
                    clust_driver_unwatch((*s).driver, (*p).fd, (*w).writing);
                    if (prev as usize) == 0 { (*s).waiting = next as var *(); }
                    else { (*prev).next = next; }
                    complete(s, f, p as var *());
                    release(w as var *u8);
                    w = next;
                    continue;
                }
            }
            prev = w;
            w = next;
        }
    }
}

pub unsafe fn poll_ready(s: var *Owner, error: i32) {
    unsafe* {
        if ((*s).ring as usize) != 0 {
            assert(error >= 0);
            pump(s);
            return;
        }
        if (*s).changed != 0 || error < 0 { resolve(s, 0, error); }
        loop {
            let token = clust_driver_event((*s).driver);
            if token == 0 { return; }
            resolve(s, token, 0);
        }
    }
}

// A cancellation CQE only acknowledges the control request. Keep the
// packet and lease until the original request also has a terminal CQE.
unsafe fn pump(s: var *Owner) {
    unsafe* {
        let ring = (*s).ring;
        if (*s).changed != 0 {
            var current = (*s).waiting as var *Wait;
            while (current as usize) != 0 {
                if (*current).cancelling == 0 && cancelled((*current).fiber) {
                    (*current).cancelling = 1;
                    let target = (*current).token;
                    crate.ring.publish(ring, 8, -1, (0 as usize) as var *u8, 0, target,
                                       target + crate.ring.CONTROL);
                }
                current = (*current).next;
            }
        }
        crate.ring.flush(ring);
        var budget: usize = 64;
        while budget != 0 {
            var result: i32 = 0;
            let id = crate.ring.next(ring, &var result);
            if id == 0 { break; }
            let control = id >= crate.ring.CONTROL;
            let token = if control { id - crate.ring.CONTROL } else { id };
            var w = (*s).waiting as var *Wait;
            var prev = (0 as usize) as var *Wait;
            while (w as usize) != 0 && (*w).token != token {
                prev = w;
                w = (*w).next;
            }
            assert((w as usize) != 0);
            let p = (*w).packet;
            if control {
                assert((*w).cancelling != 0 && (*w).acknowledged == 0);
                // Linux ENOENT and EALREADY are valid completion races.
                assert(result >= 0 || result == -2 || result == -114);
                (*w).acknowledged = 1;
            } else {
                assert((*w).terminal == 0);
                (*w).terminal = 1;
                (*p).result = result as i64;
                if result >= 0 && ((*p).op == 4 || (*p).op == 5) { (*p).result = 0; }
            }
            if (*w).terminal != 0 && (*w).acknowledged == (*w).cancelling {
                if (prev as usize) == 0 { (*s).waiting = (*w).next as var *(); }
                else { (*prev).next = (*w).next; }
                complete(s, (*w).fiber, p as var *());
                release(w as var *u8);
            }
            budget -= 1;
        }
    }
}
