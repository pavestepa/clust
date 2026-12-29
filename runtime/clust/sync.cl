// The monitor and its single condition share a lifetime and a mutex.
// All participants must finish before the scope callback returns.
extern "C" fn clust_posix_monitor_create_v1(body: extern "C" (var *(), var *()) => i32, out: var *var *()): i32;
extern "C" fn clust_posix_monitor_destroy_v1(monitor: var *());
extern "C" fn clust_posix_lock_v1(monitor: var *());
extern "C" fn clust_posix_unlock_v1(monitor: var *());
extern "C" fn clust_posix_wait_v1(monitor: var *());
extern "C" fn clust_posix_signal_v1(monitor: var *());
extern "C" fn clust_posix_broadcast_v1(monitor: var *());

pub unsafe fn with_monitor(body: extern "C" (var *(), var *()) => i32, context: var *()): i32 {
    unsafe* {
        var monitor = (0 as usize) as var *();
        let status = clust_posix_monitor_create_v1(body, &var monitor);
        if status != 0 { return status; }
        let result = body(monitor, context);
        clust_posix_monitor_destroy_v1(monitor);
        return result;
    }
}

pub unsafe fn monitor_lock(monitor: var *()) {
    unsafe* { clust_posix_lock_v1(monitor); }
}

pub unsafe fn monitor_unlock(monitor: var *()) {
    unsafe* { clust_posix_unlock_v1(monitor); }
}

// Hold the mutex on entry. Always recheck the protected predicate on return.
pub unsafe fn monitor_wait(monitor: var *()) {
    unsafe* { clust_posix_wait_v1(monitor); }
}

pub unsafe fn monitor_signal(monitor: var *()) {
    unsafe* { clust_posix_signal_v1(monitor); }
}

pub unsafe fn monitor_broadcast(monitor: var *()) {
    unsafe* { clust_posix_broadcast_v1(monitor); }
}

// Permits preserve notifications sent before a wait. The mutex serializes
// publication, cancellation and closure, including all predicate checks.
#[repr(C)]
struct WakeQueue {
    pub monitor: var *()
    pub pending: u64
    pub waiting: u64
    pub closed: u32
}

pub const WAKE_READY: i32 = 0;
pub const WAKE_CANCELLED: i32 = 1;
pub const WAKE_CLOSED: i32 = 2;
pub const WAKE_FULL: i32 = 3;

pub unsafe fn with_wake_queue(body: extern "C" (var *(), var *()) => i32, context: var *()): i32 {
    unsafe* {
        var monitor = (0 as usize) as var *();
        let status = clust_posix_monitor_create_v1(body, &var monitor);
        if status != 0 { return status; }
        var state = WakeQueue { monitor: monitor, pending: 0, waiting: 0, closed: 0 };
        let result = body(&var state as var *(), context);
        assert(state.waiting == 0);
        clust_posix_monitor_destroy_v1(monitor);
        return result;
    }
}

// A rejected batch publishes nothing. One permit signals one waiter.
// A batch lets every waiter recheck the count under the same mutex.
pub unsafe fn wake_post(queue: var *(), count: u64): i32 {
    unsafe* {
        let q = queue as var *WakeQueue;
        let m = (*q).monitor;
        monitor_lock(m);
        let limit: u64 = 18446744073709551615;
        var result = WAKE_READY;
        if (*q).closed != 0 { result = WAKE_CLOSED; }
        else if count > limit - (*q).pending { result = WAKE_FULL; }
        else if count != 0 {
            (*q).pending = (*q).pending + count;
            if count == 1 { monitor_signal(m); }
            else { monitor_broadcast(m); }
        }
        monitor_unlock(m);
        return result;
    }
}

// A non-null token starts at zero and belongs to exactly one queue. Only
// wake_cancel may write it while any wait or cancellation can still run.
pub unsafe fn wake_wait(queue: var *(), token: *u32): i32 {
    unsafe* {
        let q = queue as var *WakeQueue;
        let m = (*q).monitor;
        monitor_lock(m);
        while (*q).pending == 0 && (*q).closed == 0 && ((token as usize) == 0 || *token == 0) {
            (*q).waiting = (*q).waiting + 1;
            monitor_wait(m);
            (*q).waiting = (*q).waiting - 1;
        }
        var result = WAKE_READY;
        if (token as usize) != 0 && *token != 0 { result = WAKE_CANCELLED; }
        else if (*q).pending != 0 { (*q).pending = (*q).pending - 1; }
        else { result = WAKE_CLOSED; }
        monitor_unlock(m);
        return result;
    }
}

pub unsafe fn wake_cancel(queue: var *(), token: var *u32) {
    unsafe* {
        let q = queue as *WakeQueue;
        let m = (*q).monitor;
        monitor_lock(m);
        // A single signal might select an unrelated waiter.
        if *token == 0 {
            *token = 1;
            monitor_broadcast(m);
        }
        monitor_unlock(m);
    }
}

// Close admission, drain previously published permits, then report closure.
pub unsafe fn wake_close(queue: var *()) {
    unsafe* {
        let q = queue as var *WakeQueue;
        let m = (*q).monitor;
        monitor_lock(m);
        if (*q).closed == 0 {
            (*q).closed = 1;
            monitor_broadcast(m);
        }
        monitor_unlock(m);
    }
}

pub unsafe fn wake_waiters(queue: var *()): u64 {
    unsafe* {
        let q = queue as *WakeQueue;
        let m = (*q).monitor;
        monitor_lock(m);
        let waiting = (*q).waiting;
        monitor_unlock(m);
        return waiting;
    }
}
