// The caller reads errno immediately after a failed POSIX operation.
extern "C" fn clust_posix_errno_v1(): i32;
extern "C" fn clust_posix_monotonic_ns_v1(out: var *u64): i32;
extern "C" fn clust_posix_scoped_thread_v1(entry: extern "C" (var *()) => var *(), context: var *(), result: var *var *()): i32;

extern "C" fn clust_posix_with_worker_v1(entry: extern "C" (var *()) => var *(), context: var *(),
    during: extern "C" (var *()) => (), owner: var *(), result: var *var *()): i32;

pub fn last_error(): i32 {
    unsafe* { return clust_posix_errno_v1(); }
}

pub fn monotonic_ns(var out: u64): i32 {
    unsafe* { return clust_posix_monotonic_ns_v1(&var out); }
}

// The entry must be safe to run on another thread, return normally and
// leave no pending accesses. The context must remain valid until join.
// A successful call stores the returned address in the caller's result.
pub unsafe fn scoped_thread(entry: extern "C" (var *()) => var *(), context: var *(), result: var *var *()): i32 {
    unsafe* { return clust_posix_scoped_thread_v1(entry, context, result); }
}

// Both callbacks are borrowed until return. The owner callback runs once
// after a successful start. Only synchronized data can be shared.
pub unsafe fn with_worker(entry: extern "C" (var *()) => var *(), context: var *(),
    during: extern "C" (var *()) => (), owner: var *(), result: var *var *()): i32 {
    unsafe* { return clust_posix_with_worker_v1(entry, context, during, owner, result); }
}
