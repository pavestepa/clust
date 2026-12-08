//! C ABI for an owner-local LLVM root frame. The scheduler drives the same
//! boxed phase across yields and timers. The root owns its frame until return.
use crate::continuation::{Phase, Runnable, Step};
use std::{
    ffi::c_void,
    time::{Duration, Instant},
};

type Resume = unsafe extern "C" fn(*mut c_void, *mut bool, *mut c_void, *mut Request) -> u32;

#[repr(C)]
pub struct Request {
    delay: u64,
    child: *mut c_void,
    resume: Option<Resume>,
    result: *mut c_void,
}
extern "C" {
    fn free(p: *mut c_void);
}
struct Activation {
    address: *mut c_void,
    result: *mut c_void,
    resume: Resume,
    heap_owned: bool,
}
impl Drop for Activation {
    fn drop(&mut self) {
        if self.heap_owned {
            unsafe { free(self.address) }
        }
    }
}
struct Frame {
    stack: Vec<Activation>,
    fault: *mut bool,
}
impl Runnable for Frame {
    fn run(mut self: Box<Self>) -> Step {
        loop {
            let mut request = Request {
                delay: 0,
                child: std::ptr::null_mut(),
                resume: None,
                result: std::ptr::null_mut(),
            };
            let active = self.stack.last().expect("missing continuation frame");
            let status =
                unsafe { (active.resume)(active.address, self.fault, active.result, &mut request) };
            match status {
                0 => {
                    self.stack.pop();
                    if self.stack.is_empty() {
                        return Step::Complete;
                    }
                }
                1 => return Step::Ready(self),
                2 => match Instant::now().checked_add(Duration::from_millis(request.delay)) {
                    Some(deadline) => return Step::SleepUntil(deadline, self),
                    None => unsafe {
                        *self.fault = true;
                    },
                },
                3 => self.stack.push(Activation {
                    address: request.child,
                    result: request.result,
                    resume: request.resume.expect("missing child resume entry"),
                    heap_owned: true,
                }),
                _ => std::process::abort(),
            }
        }
    }
}

/// # Safety
/// The generated root provides a pinned frame, initialized fault byte, result
/// slot of the resume function's result type, and a matching resume entry.
/// All arguments remain valid until the scheduler has drained its ready queue.
#[no_mangle]
pub unsafe extern "C" fn clust_runtime_root_v1(
    address: *mut c_void,
    fault: *mut bool,
    result: *mut c_void,
    resume: Resume,
) {
    let phase = Box::new(Frame {
        stack: vec![Activation {
            address,
            result,
            resume,
            heap_owned: false,
        }],
        fault,
    }) as Phase;
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    {
        let run = crate::io::IoDriver::from_environment(256)
            .and_then(|mut driver| crate::continuation::run_with_driver([phase], &mut driver));
        if let Err(error) = run {
            eprintln!("Clust I/O driver failed: {error}");
            unsafe {
                *fault = true;
            }
        }
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    crate::continuation::run([phase]);
}
