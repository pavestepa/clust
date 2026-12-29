pub extern "C" fn queue_scope(body: extern "C" (var *(), var *()) => i32, context: var *()): i32 {
    unsafe* { return with_wake_queue(body, context); }
}

pub extern "C" fn queue_post(queue: var *(), count: u64): i32 {
    unsafe* { return wake_post(queue, count); }
}

pub extern "C" fn queue_wait(queue: var *(), token: *u32): i32 {
    unsafe* { return wake_wait(queue, token); }
}

pub extern "C" fn queue_cancel(queue: var *(), token: var *u32) {
    unsafe* { wake_cancel(queue, token); }
}

pub extern "C" fn queue_close(queue: var *()) {
    unsafe* { wake_close(queue); }
}

pub extern "C" fn queue_waiters(queue: var *()): u64 {
    unsafe* { return wake_waiters(queue); }
}

pub extern "C" fn monitor_scope(body: extern "C" (var *(), var *()) => i32, context: var *()): i32 {
    unsafe* { return with_monitor(body, context); }
}

// The producer can only publish after the consumer acknowledges the
// previous payload. Both participants observe the same protected predicate.
#[repr(C)]
struct Handoff {
    pub monitor: var *()
    pub full: u32
    pub value: u64
}

pub extern "C" fn send_value(slot: var *Handoff, value: u64) {
    unsafe* {
        let m = (*slot).monitor;
        monitor_lock(m);
        while (*slot).full != 0 { monitor_wait(m); }
        (*slot).value = value;
        (*slot).full = 1;
        monitor_signal(m);
        monitor_unlock(m);
    }
}

pub extern "C" fn receive_value(slot: var *Handoff): u64 {
    unsafe* {
        let m = (*slot).monitor;
        monitor_lock(m);
        while (*slot).full == 0 { monitor_wait(m); }
        let value = (*slot).value;
        (*slot).full = 0;
        monitor_signal(m);
        monitor_unlock(m);
        return value;
    }
}

// Exercise the entire scoped lifetime from Clust. The parent owns the
// context until join, including the worker's thread-exit callback.
#[repr(C)]
struct WorkerProbe {
    pub queue: var *()
    pub key: var *()
    pub token: var *u32
    pub exits: var *u32
    pub mode: i32
    pub observed: i32
}

pub extern "C" fn probe_exit(context: var *()) {
    unsafe* {
        let p = context as var *WorkerProbe;
        assert((thread_value((*p).key) as usize) == 0);
        atomic_fetch_add((*p).exits, 1, "relaxed");
    }
}

pub extern "C" fn probe_wait(context: var *()): var *() {
    unsafe* {
        let p = context as var *WorkerProbe;
        assert(thread_bind((*p).key, context) == 0);
        (*p).observed = wake_wait((*p).queue, (*p).token as *u32);
        return thread_value((*p).key);
    }
}

pub extern "C" fn probe_notify(context: var *()) {
    unsafe* {
        let p = context as *WorkerProbe;
        let queue = (*p).queue;
        if (*p).mode == WAKE_READY { assert(wake_post(queue, 1) == WAKE_READY); }
        else if (*p).mode == WAKE_CANCELLED { wake_cancel(queue, (*p).token); }
        else { wake_close(queue); }
    }
}

pub extern "C" fn probe_join(key: var *(), context: var *()): i32 {
    unsafe* {
        let p = context as var *WorkerProbe;
        (*p).key = key;
        var result = (0 as usize) as var *();
        let err = with_worker(probe_wait, context, probe_notify, context, &var result);
        if err != 0 { return err; }
        if result != context || (*p).observed != (*p).mode { return -1; }
        if atomic_load((*p).exits, "relaxed") != 1 { return -2; }
        if (thread_value(key) as usize) != 0 { return -3; }
        return 0;
    }
}

pub extern "C" fn probe_queue(queue: var *(), context: var *()): i32 {
    unsafe* {
        let p = context as var *WorkerProbe;
        (*p).queue = queue;
        return with_thread_key(probe_exit, probe_join, context);
    }
}

pub extern "C" fn exercise_worker(mode: i32): i32 {
    unsafe* {
        var token: u32 = 0;
        var exits: u32 = 0;
        let empty = (0 as usize) as var *();
        var probe = WorkerProbe { queue: empty, key: empty, token: &var token,
            exits: &var exits, mode: mode, observed: -1 };
        return with_wake_queue(probe_queue, &var probe as var *());
    }
}
