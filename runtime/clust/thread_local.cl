// The key is an opaque borrow. No participant may retain it after the body
// returns. Only callbacks that finish normally can own a thread value.
extern "C" fn clust_posix_key_create_v1(cleanup: extern "C" (var *()) => (),
    body: extern "C" (var *(), var *()) => i32, out: var *var *()): i32;
extern "C" fn clust_posix_key_delete_v1(key: var *());
extern "C" fn clust_posix_key_get_v1(key: var *()): var *();
extern "C" fn clust_posix_key_bind_v1(key: var *(), value: var *()): i32;
extern "C" fn clust_posix_key_take_v1(key: var *()): var *();

// Transfer one non-null value on success. A rejected transfer leaves both
// the original thread value and the incoming owner untouched.
pub unsafe fn thread_bind(key: var *(), value: var *()): i32 {
    unsafe* { return clust_posix_key_bind_v1(key, value); }
}

pub unsafe fn thread_value(key: var *()): var *() {
    unsafe* { return clust_posix_key_get_v1(key); }
}

// Removing the value first prevents a second cleanup at thread exit.
pub unsafe fn thread_take(key: var *()): var *() {
    unsafe* { return clust_posix_key_take_v1(key); }
}

// The body joins every worker before returning, including error paths.
// Worker destructors run at thread exit. The caller stays alive, so drain
// its value explicitly while the key and callback are both still valid.
pub unsafe fn with_thread_key(cleanup: extern "C" (var *()) => (),
    body: extern "C" (var *(), var *()) => i32, context: var *()): i32 {
    unsafe* {
        var key = (0 as usize) as var *();
        let status = clust_posix_key_create_v1(cleanup, body, &var key);
        if status != 0 { return status; }
        let result = body(key, context);
        let last = thread_take(key);
        if (last as usize) != 0 { cleanup(last); }
        clust_posix_key_delete_v1(key);
        return result;
    }
}
