extern "C" fn verify_teardown(value: var *());
extern "C" fn host_key_body(key: var *(), context: var *()): i32;

// Run this exported Clust entry at worker exit, even after the callback
// that installed the value has already returned.
pub extern "C" fn key_cleanup(value: var *()) {
    unsafe* { verify_teardown(value); }
}

pub extern "C" fn exercise_key(context: var *(), mode: i32): i32 {
    unsafe* {
        if mode == 1 { return with_thread_key(null, host_key_body, context); }
        if mode == 2 { return with_thread_key(key_cleanup, null, context); }
        return with_thread_key(key_cleanup, host_key_body, context);
    }
}

pub extern "C" fn bind_value(key: var *(), value: var *()): i32 {
    unsafe* { return thread_bind(key, value); }
}

pub extern "C" fn get_value(key: var *()): var *() {
    unsafe* { return thread_value(key); }
}

pub extern "C" fn take_value(key: var *()): var *() {
    unsafe* { return thread_take(key); }
}

pub extern "C" fn mark_exit(count: var *u32) {
    unsafe* { atomic_fetch_add(count, 1, "relaxed"); }
}
