extern "C" fn host_step(context: var *()): var *();
extern "C" fn host_error(): i32;

pub extern "C" fn request_layout(field: i32): usize {
    if field == 0 { return size_of<Request>(); }
    if field == 1 { return align_of<Request>(); }
    if field == 2 { return offset_of<Request>(delay); }
    if field == 3 { return offset_of<Request>(child); }
    if field == 4 { return offset_of<Request>(resume); }
    return offset_of<Request>(result);
}

pub extern "C" fn clust_step(context: var *()): var *() {
    unsafe* { return host_step(context); }
}

pub extern "C" fn choose_step(which: i32): extern "C" (var *()) => var *() {
    if which == 0 { return null; }
    if which == 1 { return host_step; }
    return clust_step;
}

pub extern "C" fn launch(which: i32, context: var *(), result: var *var *()): i32 {
    unsafe* {
        let step = choose_step(which);
        return scoped_thread(step, context, result);
    }
}

pub extern "C" fn notify(cb: extern "C" (i32) => (), status: i32) {
    unsafe* { if cb != null { cb(status); } }
}

pub extern "C" fn error_code(): i32 {
    unsafe* { if host_error() < 0 { return last_error(); } }
    return 0;
}

pub extern "C" fn read_clock(out: var *u64): i32 {
    var now: u64 = 0;
    let status = monotonic_ns(now);
    unsafe* { if status == 0 { *out = now; } }
    return status;
}

pub extern "C" fn overlap(entry: extern "C" (var *()) => var *(), worker: var *(),
                          during: extern "C" (var *()) => (), owner: var *(), result: var *var *()): i32 {
    unsafe* { return with_worker(entry, worker, during, owner, result); }
}
