mod io_frame;
mod ring;
mod service;
mod transfers;
mod workers;
mod timers;
mod request;
mod leaf_memory;
mod state;
use crate.request.Request;
use crate.state.{Owner, Fiber, Activation, zeroed, enqueue, dequeue, create, pop, cancel, cancelled};
use crate.leaf_memory.{release, copy};

pub extern "C" fn clust_task_ready_v1(task: *Fiber): i32 {
    unsafe* { return (*task).complete as i32; }
}

pub extern "C" fn clust_task_drop_v1(slot: *var *Fiber) {
    unsafe* {
        let f = *slot;
        assert((*f).consumed == 0);
        (*f).consumed = 1;
        if (*f).complete != 0 { release(f as var *u8); }
        else { cancel(f); }
    }
}

// A fork schedules child, handle publication and parent in that order.
// A join also schedules delivery separately, including already completed tasks.
const RESUME: u32 = 0;
const PUBLISH: u32 = 1;
const DELIVER: u32 = 2;
const DRAIN: u32 = 3;
const WORK: u32 = 4;

unsafe fn finish(s: var *Owner, f: var *Fiber) {
    unsafe* {
        if (*f).children != 0 {
            (*f).draining = 1;
            cancel(f);
            return;
        }
        let parent = (*f).parent;
        (*f).complete = 1;
        if (parent as usize) == 0 { return; }
        (*f).parent = (0 as usize) as var *Fiber;
        let waiter = (*f).waiter;
        if (waiter as usize) != 0 { enqueue(s, waiter); }
        else if (*f).consumed != 0 { release(f as var *u8); }
        (*parent).children = (*parent).children - 1;
        if (*parent).children == 0 && (*parent).draining != 0 {
            (*parent).phase = DRAIN;
            enqueue(s, parent);
        }
    }
}

unsafe fn spawn_child(s: var *Owner, f: var *Fiber, req: var *Request) {
    unsafe* {
        let child = create(s, f, req, true);
        (*f).children = (*f).children + 1;
        (*f).completion = child as var *();
        (*f).output = (*req).result;
        (*f).phase = PUBLISH;
        enqueue(s, child);
        enqueue(s, f);
    }
}

unsafe fn wait_child(s: var *Owner, f: var *Fiber, req: var *Request, discard: bool) {
    unsafe* {
        let child = (*req).child as var *Fiber;
        assert((*child).consumed == 0);
        (*child).consumed = 1;
        if discard { cancel(child); }
        (*f).discard = if discard { 1 } else { 0 };
        (*f).output = (*req).result;
        (*f).completion = (*req).child;
        (*f).phase = DELIVER;
        if (*child).complete != 0 { enqueue(s, f); }
        else { (*child).waiter = f; }
    }
}

unsafe fn deliver(s: var *Owner, f: var *Fiber) {
    unsafe* {
        let child = (*f).completion as var *Fiber;
        if (*f).phase == PUBLISH {
            *((*f).output as var *var *Fiber) = child;
        } else {
            assert((*child).complete != 0);
            if (*f).discard == 0 {
                if (*child).failed != 0 { *(*f).fault = true; }
                else { copy((*f).output as var *u8, (*child).storage as *u8, (*child).bytes); }
            }
            release(child as var *u8);
        }
        (*f).phase = RESUME;
        enqueue(s, f);
    }
}

unsafe fn dispatch(s: var *Owner, f: var *Fiber) {
    unsafe* {
        let phase = (*f).phase;
        if phase == PUBLISH || phase == DELIVER { deliver(s, f); return; }
        if phase == DRAIN { finish(s, f); return; }
        if phase == WORK { crate.workers.commit(s, f); return; }
        let fault = (*f).fault;
        if (*f).suspended != 0 && cancelled(f) { *fault = true; }
        (*f).suspended = 1;
        let empty = (0 as usize) as var *();
        loop {
            let a = (*f).active;
            let req = &var (*s).request;
            (*req).delay = 0;
            (*req).child = empty;
            (*req).resume = null;
            (*req).result = empty;
            let entry = (*a).entry;
            let code = entry((*a).frame, fault, (*a).result, req);
            if code == 0 {
                pop(f);
                if ((*f).active as usize) == 0 { finish(s, f); return; }
            } else if code == 1 { enqueue(s, f); return; }
            else if code == 2 { crate.timers.park(s, f, (*req).delay); return; }
            else if code == 3 || code == 8 {
                let top = if a == &var (*f).first { &var (*f).nested }
                    else { zeroed(size_of<Activation>()) as var *Activation };
                (*top).previous = a;
                (*top).frame = (*req).child;
                (*top).entry = (*req).resume;
                (*top).result = (*req).result;
                (*top).owned = if code == 3 { 1 } else { 0 };
                (*f).active = top;
            } else if code == 4 { spawn_child(s, f, req); return; }
            else if code == 5 || code == 6 { wait_child(s, f, req, code == 6); return; }
            else if code == 7 {
                (*f).phase = WORK;
                crate.workers.submit(s, f, req);
                return;
            } else if code == 9 && (*s).io_enabled != 0 {
                if crate.transfers.begin(s, f, req) {
                    (*f).phase = WORK;
                    crate.workers.submit(s, f, req);
                }
                return;
            } else { assert(false); }
        }
    }
}

extern "C" fn clust_driver_open(): var *();
extern "C" fn clust_driver_ring(driver: var *()): var *();
extern "C" fn clust_driver_close(driver: var *());
extern "C" fn clust_driver_wait(driver: var *(), timeout: u64): i32;

unsafe fn run(io: u32, frame: var *(), fault: var *bool, result: var *(),
              entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32) {
    unsafe* {
        let driver = clust_driver_open();
        if (driver as usize) == 0 { *fault = true; return; }
        let s = zeroed(size_of<Owner>()) as var *Owner;
        (*s).driver = driver;
        (*s).ring = clust_driver_ring(driver);
        (*s).io_enabled = io;
        let req = &var (*s).request;
        (*req).child = frame;
        (*req).resume = entry;
        let root = create(s, (0 as usize) as var *Fiber, req, false);
        (*root).fault = fault;
        (*(*root).active).result = result;
        enqueue(s, root);
        while (*root).complete == 0 {
            if (*s).pending != 0 { crate.workers.collect(s); }
            if (*s).count != 0 { crate.timers.wake(s); }
            if ((*s).waiting as usize) != 0 {
                crate.transfers.poll_ready(s, clust_driver_wait(driver, 0));
            }
            (*s).changed = 0;
            if ((*s).head as usize) == 0 {
                assert((*s).pending != 0 || (*s).count != 0 || (*s).admitted != 0);
                let status = clust_driver_wait(driver, crate.timers.remaining(s));
                if status < 0 { *fault = true; crate.transfers.poll_ready(s, status); }
            } else {
                var budget: usize = 64;
                while budget != 0 {
                    let f = dequeue(s);
                    if (f as usize) == 0 { break; }
                    dispatch(s, f);
                    budget -= 1;
                }
            }
        }
        assert((*s).admitted == 0 && (*s).pending == 0 && (*s).count == 0 && ((*s).head as usize) == 0);
        crate.workers.shutdown(s);
        clust_driver_close(driver);
        release((*s).heap as var *u8);
        release(root as var *u8);
        release(s as var *u8);
    }
}

pub extern "C" fn clust_runtime_root_v1(frame: var *(), fault: var *bool, result: var *(),
        entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32) {
    unsafe* { run(0, frame, fault, result, entry); }
}

pub extern "C" fn clust_runtime_root_v2(frame: var *(), fault: var *bool, result: var *(),
        entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32) {
    unsafe* { run(0, frame, fault, result, entry); }
}

// An explicit version gate keeps status 9 out of v1 and v2 applications.
pub extern "C" fn clust_runtime_root_v3(frame: var *(), fault: var *bool, result: var *(),
        entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32) {
    unsafe* { run(1, frame, fault, result, entry); }
}
