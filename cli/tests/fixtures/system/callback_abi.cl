#[repr(C)]
struct Binding {
    pub context: var *()
    pub apply: extern "C" (var *(), *i32, *i32, var *i32) => u32
}

extern "C" fn host_add(context: var *(), a: *i32, b: *i32, out: var *i32): u32;

pub extern "C" fn add(context: var *(), a: *i32, b: *i32, out: var *i32): u32 {
    unsafe* {
        *out = *a + *b + *(context as *i32);
        return 1;
    }
}

pub extern "C" fn select_add(which: i32): extern "C" (var *(), *i32, *i32, var *i32) => u32 {
    if which == 0 { return null; }
    if which == 1 { return host_add; }
    return add;
}

pub extern "C" fn invoke(binding: *Binding, a: *i32, b: *i32, out: var *i32): u32 {
    unsafe* {
        let handler = (*binding).apply;
        if handler == null { return 0; }
        return handler((*binding).context, a, b, out);
    }
}
