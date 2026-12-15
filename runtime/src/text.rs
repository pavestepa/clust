// Immutable text may escape through a slice, a return value or a task.
// The executable owns the backing bytes until all its frames have drained.
static TEXT: std::sync::Mutex<Vec<Box<str>>> = std::sync::Mutex::new(Vec::new());

fn join_text(a: &str, b: &str) -> Option<*const u8> {
    let mut text = String::new();
    text.try_reserve_exact(a.len().checked_add(b.len())?).ok()?;
    text.push_str(a);
    text.push_str(b);
    let bytes = text.into_boxed_str();
    let mut owned = TEXT.lock().ok()?;
    owned.try_reserve(1).ok()?;
    owned.push(bytes);
    Some(owned.last()?.as_ptr())
}

// The generated ABI supplies valid UTF-8 byte ranges for the duration of the call.
#[no_mangle]
unsafe extern "C" fn clust_text_join_v1(
    a: *const u8,
    n: usize,
    b: *const u8,
    m: usize,
) -> *const u8 {
    let a = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(a, n)) };
    let b = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(b, m)) };
    join_text(a, b).unwrap_or(std::ptr::null())
}

// Called only at executable exit, after task completion and cleanup.
#[no_mangle]
unsafe extern "C" fn clust_text_finish_v1() {
    if let Ok(mut owned) = TEXT.lock() {
        *owned = Vec::new();
    }
}
