// Stable C ABI shared with native_frame.rs. Frame storage and the result
// slot belong to the caller until the scheduler has drained the activation.
#[repr(C)]
pub struct Request {
    pub delay: u64
    pub child: var *()
    pub resume: extern "C" (var *(), var *bool, var *(), var *Request) => u32
    pub result: var *()
}

// Additional descriptor for status 9 on version 3 roots.
#[repr(C)]
pub struct Transfer {
    pub op: u32
    pub fd: i32
    pub offset: u64
    pub data: var *u8
    pub length: usize
}
