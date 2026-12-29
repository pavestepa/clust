// Stable C ABI shared with native_frame.rs. Frame storage and the result
// slot belong to the caller until the scheduler has drained the activation.
#[repr(C)]
pub struct Request {
    pub delay: u64
    pub child: var *()
    pub resume: extern "C" (var *(), var *bool, var *(), var *Request) => u32
    pub result: var *()
}

// A borrowed callback registration for a root or a status-8 child.
// The scheduler's private Activation has a different layout.
#[repr(C)]
pub struct ResumeBinding {
    pub context: var *()
    pub entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32
}

unsafe fn dispatch_resume(entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32,
                          frame: var *(), fault: var *bool, result: var *(), out: var *Request): u32 {
    unsafe* {
        (*out).delay = 0;
        (*out).child = (0 as usize) as var *();
        (*out).resume = null;
        (*out).result = (0 as usize) as var *();
        if entry == null {
            *fault = true;
            return 0;
        }
        // An existing cancellation or fault must reach the cleanup step.
        return entry(frame, fault, result, out);
    }
}

// Save the incoming child before resetting the same record for output.
pub extern "C" fn clust_resume_once_v1(request: var *Request, fault: var *bool): u32 {
    unsafe* {
        return dispatch_resume((*request).resume, (*request).child, fault, (*request).result, request);
    }
}

// This entry itself has the Resume ABI. A caller may retain the registration
// across yield and timer returns, through the final completion callback.
pub extern "C" fn clust_resume_entry_v1(binding: var *(), fault: var *bool, result: var *(), out: var *Request): u32 {
    unsafe* {
        let registration = binding as *ResumeBinding;
        return dispatch_resume((*registration).entry, (*registration).context, fault, result, out);
    }
}
