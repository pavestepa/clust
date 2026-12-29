// These calls must stay independent of managed strings, arrays and tasks.
extern "C" fn malloc(bytes: usize): var *u8;
extern "C" fn free(data: var *u8);
extern "C" fn memcpy(dst: var *u8, src: *u8, bytes: usize): var *u8;

pub fn reserve(bytes: usize): var *u8 {
    unsafe* { return malloc(bytes); }
}

pub unsafe fn release(data: var *u8) {
    unsafe* { free(data); }
}

pub unsafe fn copy(dst: var *u8, src: *u8, bytes: usize) {
    if bytes != 0 { unsafe* { memcpy(dst, src, bytes); } }
}
