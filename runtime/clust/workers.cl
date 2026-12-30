use crate.request.Request;
use crate.transfers.clust_file_work;
use crate.state.{Owner, Fiber, enqueue, cancelled, zeroed};
use crate.leaf_memory.{release, copy};

extern "C" fn clust_worker_count(): usize;
extern "C" fn clust_thread_start(entry: extern "C" (var *()) => var *(), arg: var *()): var *();
extern "C" fn clust_thread_join(thread: var *());
extern "C" fn clust_worker_report(submitted: usize, stolen: usize);
extern "C" fn clust_gate_new(): var *();
extern "C" fn clust_posix_monitor_destroy_v1(gate: var *());
extern "C" fn clust_posix_lock_v1(gate: var *());
extern "C" fn clust_posix_unlock_v1(gate: var *());
extern "C" fn clust_posix_wait_v1(gate: var *());
extern "C" fn clust_posix_signal_v1(gate: var *());
extern "C" fn clust_posix_broadcast_v1(gate: var *());
extern "C" fn clust_driver_notify(driver: var *());

// No activation or result address is read by a worker. The ticket returns
// unchanged to the owner, which holds the only right to resume the fiber.
#[repr(C)]
struct Job {
    pub next: var *Job
    pub prev: var *Job
    pub ticket: var *Fiber
    pub packet: var *()
    pub entry: extern "C" (var *(), var *bool, var *(), var *Request) => u32
    pub bytes: usize
    pub failed: u8
    pub skip: u8
}

#[repr(C)]
struct Lane {
    pub head: var *Job
    pub tail: var *Job
    pub pool: var *()
    pub number: usize
    pub thread: var *()
}

#[repr(C)]
struct Pool {
    pub gate: var *()
    pub done: var *()
    pub parking: u32
    pub driver: var *()
    pub lanes: var *Lane
    pub count: usize
    pub submitted: usize
    pub stolen: usize
    pub stopping: u32
    pub ready: Lane
}

unsafe fn push(q: var *Lane, j: var *Job) {
    unsafe* {
        let tail = (*q).tail;
        (*j).prev = tail;
        (*j).next = (0 as usize) as var *Job;
        if (tail as usize) == 0 { (*q).head = j; }
        else { (*tail).next = j; }
        (*q).tail = j;
    }
}

unsafe fn take(q: var *Lane, steal: bool): var *Job {
    unsafe* {
        let j = if steal { (*q).tail } else { (*q).head };
        if (j as usize) != 0 {
            let prev = (*j).prev;
            let next = (*j).next;
            if (prev as usize) == 0 { (*q).head = next; }
            else { (*prev).next = next; }
            if (next as usize) == 0 { (*q).tail = prev; }
            else { (*next).prev = prev; }
        }
        return j;
    }
}

// Separate monitors guard job admission and completed work. No thread holds
// both. A wake byte is needed only for a mixed I/O or timer wait.
pub extern "C" fn clust_worker_loop(context: var *()): var *() {
    unsafe* {
        let lane = context as var *Lane;
        let pool = (*lane).pool as var *Pool;
        let gate = (*pool).gate;
        let none = (0 as usize) as var *();
        clust_posix_lock_v1(gate);
        while (*pool).stopping == 0 {
            var j = take(lane, false);
            var i: usize = 1;
            while (j as usize) == 0 && i < (*pool).count {
                let other = ((*lane).number + i) % (*pool).count;
                j = take((*pool).lanes + other, true);
                if (j as usize) != 0 { (*pool).stolen = (*pool).stolen + 1; }
                i += 1;
            }
            if (j as usize) == 0 { clust_posix_wait_v1(gate); }
            else {
                clust_posix_unlock_v1(gate);
                let entry = (*j).entry;
                if (*j).skip == 0 {
                    entry((*j).packet, &var (*j).failed as var *bool, none, none as var *Request);
                }
                let done = (*pool).done;
                clust_posix_lock_v1(done);
                push(&var (*pool).ready, j);
                if (*pool).parking == 1 { clust_posix_signal_v1(done); }
                if (*pool).parking == 2 { clust_driver_notify((*pool).driver); }
                (*pool).parking = 0;
                clust_posix_unlock_v1(done);
                clust_posix_lock_v1(gate);
            }
        }
        clust_posix_unlock_v1(gate);
        return none;
    }
}

unsafe fn stop(pool: var *Pool) {
    unsafe* {
        let gate = (*pool).gate;
        clust_posix_lock_v1(gate);
        (*pool).stopping = 1;
        clust_posix_broadcast_v1(gate);
        clust_posix_unlock_v1(gate);
        var i: usize = 0;
        while i < (*pool).count {
            let lane = (*pool).lanes + i;
            if ((*lane).thread as usize) != 0 { clust_thread_join((*lane).thread); }
            i += 1;
        }
        clust_worker_report((*pool).submitted, (*pool).stolen);
        clust_posix_monitor_destroy_v1((*pool).done);
        clust_posix_monitor_destroy_v1(gate);
        release((*pool).lanes as var *u8);
        release(pool as var *u8);
    }
}

unsafe fn start(driver: var *()): var *Pool {
    unsafe* {
        let count = clust_worker_count();
        let none = (0 as usize) as var *Pool;
        if count == 0 { return none; }
        let gate = clust_gate_new();
        if (gate as usize) == 0 { return none; }
        let done = clust_gate_new();
        if (done as usize) == 0 { clust_posix_monitor_destroy_v1(gate); return none; }
        let pool = zeroed(size_of<Pool>()) as var *Pool;
        (*pool).gate = gate;
        (*pool).done = done;
        (*pool).driver = driver;
        (*pool).count = count;
        (*pool).lanes = zeroed(count * size_of<Lane>()) as var *Lane;
        var i: usize = 0;
        while i < count {
            let lane = (*pool).lanes + i;
            (*lane).number = i;
            (*lane).pool = pool as var *();
            (*lane).thread = clust_thread_start(clust_worker_loop, lane as var *());
            if ((*lane).thread as usize) == 0 { stop(pool); return none; }
            i += 1;
        }
        return pool;
    }
}

pub unsafe fn submit(s: var *Owner, f: var *Fiber, req: var *Request) {
    unsafe* {
        if ((*s).pool as usize) == 0 { (*s).pool = start((*s).driver) as var *(); }
        let pool = (*s).pool as var *Pool;
        if (pool as usize) == 0 {
            if (*req).resume == clust_file_work {
                *(*f).fault = true;
                crate.transfers.complete(s, f, (*req).child);
                return;
            }
            release((*req).child as var *u8);
            *(*f).fault = true;
            (*f).phase = 0;
            enqueue(s, f);
            return;
        }
        let j = zeroed(size_of<Job>()) as var *Job;
        (*j).ticket = f;
        (*j).entry = (*req).resume;
        (*j).packet = (*req).child;
        (*j).bytes = (*req).delay as usize;
        (*f).output = (*req).result;
        (*s).pending = (*s).pending + 1;
        let gate = (*pool).gate;
        clust_posix_lock_v1(gate);
        push((*pool).lanes + ((*pool).submitted % (*pool).count), j);
        (*pool).submitted = (*pool).submitted + 1;
        clust_posix_signal_v1(gate);
        clust_posix_unlock_v1(gate);
    }
}

pub unsafe fn collect(s: var *Owner) {
    unsafe* {
        let pool = (*s).pool as var *Pool;
        // A queued file write can still be suppressed. Once a worker takes
        // the job its terminal return is the only safe release boundary.
        if (*s).changed != 0 {
            clust_posix_lock_v1((*pool).gate);
            var i: usize = 0;
            while i < (*pool).count {
                var job = (*((*pool).lanes + i)).head;
                while (job as usize) != 0 {
                    if (*job).entry == clust_file_work && cancelled((*job).ticket) { (*job).skip = 1; }
                    job = (*job).next;
                }
                i += 1;
            }
            clust_posix_unlock_v1((*pool).gate);
        }
        let gate = (*pool).done;
        clust_posix_lock_v1(gate);
        (*pool).parking = 0;
        // Arm while holding the same lock used for publication. A worker
        // finishing before the check is visible in the queue, one finishing
        // afterwards signals the condition or the readiness pipe.
        if ((*s).head as usize) == 0 && ((*s).waiting as usize) == 0 && (*s).count == 0 {
            while ((*pool).ready.head as usize) == 0 {
                (*pool).parking = 1;
                clust_posix_wait_v1(gate);
            }
        }
        var budget: usize = 64;
        while budget != 0 {
            let j = take(&var (*pool).ready, false);
            if (j as usize) == 0 { break; }
            let f = (*j).ticket;
            (*f).completion = j as var *();
            enqueue(s, f);
            (*s).pending = (*s).pending - 1;
            budget -= 1;
        }
        if ((*s).head as usize) == 0 { (*pool).parking = 2; }
        clust_posix_unlock_v1(gate);
    }
}

pub unsafe fn commit(s: var *Owner, f: var *Fiber) {
    unsafe* {
        let j = (*f).completion as var *Job;
        if (*j).entry == clust_file_work {
            crate.transfers.complete(s, f, (*j).packet);
            release(j as var *u8);
            return;
        }
        if (*j).failed != 0 {
            // A null fault pointer requests diagnostic replay only.
            let entry = (*j).entry;
            let none = (0 as usize) as var *();
            entry((*j).packet, none as var *bool, none, none as var *Request);
            *(*f).fault = true;
        } else if !cancelled(f) {
            copy((*f).output as var *u8, (*j).packet as *u8, (*j).bytes);
        }
        release((*j).packet as var *u8);
        release(j as var *u8);
        (*f).phase = 0;
        enqueue(s, f);
    }
}

pub unsafe fn shutdown(s: var *Owner) {
    unsafe* {
        if ((*s).pool as usize) != 0 { stop((*s).pool as var *Pool); }
    }
}
