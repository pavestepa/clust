//! C ABI for an owner-local LLVM root frame. The scheduler drives the same
//! boxed phase across yields and timers. The root owns its frame until return.
use crate::continuation::{CancelToken, Offload, Phase, Runnable, Step, Task};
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
    fn calloc(count: usize, size: usize) -> *mut c_void;
    fn free(p: *mut c_void);
}
// This separate symbol also prevents linking a status-7 module against an
// older scheduler that cannot dispatch worker packets.
#[no_mangle]
pub extern "C" fn clust_worker_packet_v1(size: usize) -> *mut c_void {
    unsafe { calloc(1, size.max(1)) }
}

struct Packet(*mut c_void);
// SAFETY: the emitter allocates a unique packet containing only plain values.
// No frame pointer or task handle crosses the thread boundary.
unsafe impl Send for Packet {}
impl Drop for Packet {
    fn drop(&mut self) {
        unsafe { free(self.0) }
    }
}
impl Packet {
    fn execute(self, work: Resume) -> (Self, bool) {
        let mut failed = false;
        unsafe {
            work(
                self.0,
                &mut failed,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            );
        }
        (self, failed)
    }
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
// Child results must outlive the child's activation. Keep uninitialized padding
// as MaybeUninit through the ABI transfer. LLVM supplies the exact layout size.
struct Outcome {
    failed: bool,
    storage: Vec<std::mem::MaybeUninit<u128>>,
    bytes: usize,
}

type Handle = Task<Outcome>;
type Finish = Box<dyn FnOnce(Outcome) -> Step>;

/// # Safety
/// The owner scheduler passes a live handle for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn clust_task_ready_v1(task: *const c_void) -> i32 {
    i32::from(unsafe { &*task.cast::<Handle>() }.is_finished())
}

/// # Safety
/// The slot contains a live handle transferred exactly once by MIR drop glue.
#[no_mangle]
pub unsafe extern "C" fn clust_task_drop_v1(slot: *mut *mut std::ffi::c_void) {
    unsafe {
        drop(Box::from_raw((*slot).cast::<Handle>()));
    }
}

struct Frame {
    cancel: CancelToken,
    completion: Option<(Outcome, Finish)>,
    suspended: bool,
    stack: Vec<Activation>,
    fault: *mut bool,
}
impl Frame {
    // A continuation can move between dispatches. Reborrow its fault flag
    // on each resume instead of storing a pointer into an owned result.
    fn fault_ptr(&mut self) -> *mut bool {
        self.completion
            .as_mut()
            .map_or(self.fault, |(outcome, _)| &raw mut outcome.failed)
    }
}
impl Runnable for Frame {
    fn run(mut self: Box<Self>) -> Step {
        if self.suspended && self.cancel.cancelled() {
            unsafe {
                *self.fault_ptr() = true;
            }
        }
        self.suspended = true;
        loop {
            let mut request = Request {
                delay: 0,
                child: std::ptr::null_mut(),
                resume: None,
                result: std::ptr::null_mut(),
            };
            let fault = self.fault_ptr();
            let active = self.stack.last().expect("missing continuation frame");
            let status =
                unsafe { (active.resume)(active.address, fault, active.result, &mut request) };
            match status {
                0 => {
                    self.stack.pop();
                    if self.stack.is_empty() {
                        return match self.completion.take() {
                            Some((result, finish)) => finish(result),
                            None => Step::Complete,
                        };
                    }
                }
                1 => return Step::Ready(self),
                2 => match Instant::now().checked_add(Duration::from_millis(request.delay)) {
                    Some(deadline) => {
                        return {
                            let token = self.cancel.clone();
                            Step::SleepCancelable(deadline, self, token)
                        }
                    }
                    None => unsafe {
                        *self.fault_ptr() = true;
                    },
                },
                // Status 8 borrows a slot in the pinned parent until this
                // activation pops, including cancellation and fault unwind.
                3 | 8 => self.stack.push(Activation {
                    address: request.child,
                    result: request.result,
                    resume: request.resume.expect("missing child resume entry"),
                    heap_owned: status == 3,
                }),
                4 => {
                    let token = self.cancel.clone();
                    let slot = request.result.cast::<*mut Handle>();
                    let bytes = request.delay as usize;
                    let address = request.child;
                    let resume = request.resume.expect("missing task entry");
                    return Task::spawn(
                        &token,
                        move |cancel, finish| {
                            let mut result = Outcome {
                                failed: false,
                                storage: vec![
                                    std::mem::MaybeUninit::uninit();
                                    bytes.div_ceil(16).max(1)
                                ],
                                bytes,
                            };
                            let active = Activation {
                                address,
                                result: result.storage.as_mut_ptr().cast(),
                                resume,
                                heap_owned: true,
                            };
                            let fault = std::ptr::null_mut();
                            Box::new(Frame {
                                stack: vec![active],
                                fault,
                                cancel,
                                completion: Some((result, finish)),
                                suspended: false,
                            })
                            .run()
                        },
                        move |handle| {
                            unsafe {
                                slot.write(Box::into_raw(Box::new(handle)));
                            }
                            Step::Ready(self)
                        },
                    );
                }
                5 | 6 => {
                    let task = unsafe { *Box::from_raw(request.child.cast::<Handle>()) };
                    if status == 6 {
                        return task.cancel(move || Step::Ready(self));
                    }
                    let output = request.result;
                    return task.join(move |result| {
                        if result.failed {
                            unsafe {
                                *self.fault_ptr() = true;
                            }
                        } else {
                            unsafe {
                                std::ptr::copy_nonoverlapping(
                                    result.storage.as_ptr().cast::<std::mem::MaybeUninit<u8>>(),
                                    output.cast(),
                                    result.bytes,
                                );
                            }
                        }
                        Step::Ready(self)
                    });
                }
                7 => {
                    let packet = Packet(request.child);
                    let work = request.resume.expect("missing worker entry");
                    let output = request.result;
                    let bytes = request.delay as usize;
                    return Step::Offload(Offload::new(
                        move || packet.execute(work),
                        move |(packet, failed)| {
                            if failed {
                                unsafe {
                                    // Replay only the diagnostic, never the computation.
                                    work(
                                        packet.0,
                                        std::ptr::null_mut(),
                                        std::ptr::null_mut(),
                                        std::ptr::null_mut(),
                                    );
                                    *self.fault_ptr() = true;
                                }
                            } else if !self.cancel.cancelled() {
                                unsafe {
                                    std::ptr::copy_nonoverlapping(
                                        packet.0.cast::<std::mem::MaybeUninit<u8>>(),
                                        output.cast(),
                                        bytes,
                                    );
                                }
                            }
                            Step::Ready(self)
                        },
                    ));
                }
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
        cancel: Default::default(),
        completion: None,
        suspended: false,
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

/// ABI gate for generated code using parent-owned continuation slots.
///
/// # Safety
/// The v1 root contract applies. Status 8 additionally requires the caller
/// to retain the child storage until its activation has been popped.
#[no_mangle]
pub unsafe extern "C" fn clust_runtime_root_v2(
    address: *mut c_void,
    fault: *mut bool,
    result: *mut c_void,
    resume: Resume,
) {
    unsafe { clust_runtime_root_v1(address, fault, result, resume) }
}

#[cfg(all(test, target_pointer_width = "64"))]
#[test]
fn request_matches_the_c_and_clust_resume_contract() {
    use std::mem::{align_of, offset_of, size_of};
    assert_eq!(size_of::<Option<Resume>>(), 8);
    assert_eq!(size_of::<Request>(), 32);
    assert_eq!(align_of::<Request>(), 8);
    assert_eq!(offset_of!(Request, delay), 0);
    assert_eq!(offset_of!(Request, child), 8);
    assert_eq!(offset_of!(Request, resume), 16);
    assert_eq!(offset_of!(Request, result), 24);
}
