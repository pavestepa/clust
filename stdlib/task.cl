use core.time.{Instant, Duration, instant};
use core.result.Result;
use core.sync.{AtomicI64, AtomicBool};

pub const TIMED_OUT: i32 = -16;
pub const CANCELLED: i32 = -17;
pub const ALREADY_STARTED: i32 = -18;

// At an observation boundary, a completed result has priority over expiry.
// Cancellation waits for the task's cleanup, including its descendants.
pub fn deadline<T: Copy>(task: Task<T>, end: Instant): async Result<T, i32> {
    while !task.is_finished() {
        match instant() {
            Result.Err(error) => {
                task.cancel();
                return Result.Err(error);
            },
            Result.Ok(now) => {
                if now.reached(end) {
                    task.cancel();
                    return Result.Err(TIMED_OUT);
                }
            },
        };
        sleep_millis(1);
    }
    return Result.Ok(task.join());
}

pub fn timeout<T: Copy>(task: Task<T>, duration: Duration): async Result<T, i32> {
    match instant() {
        Result.Err(error) => {
            task.cancel();
            return Result.Err(error);
        },
        Result.Ok(now) => {
            match now.checked_add(duration) {
                Result.Err(error) => {
                    task.cancel();
                    return Result.Err(error);
                },
                Result.Ok(end) => { return deadline(task, end); },
            };
        },
    };
}

pub enum Selected<A, B> {
    First(A),
    Second(B),
}

// Both handles are consumed. Deterministic left bias when both are ready.
pub fn select<A: Copy, B: Copy>(left: Task<A>, right: Task<B>): async Selected<A, B> {
    while !left.is_finished() && !right.is_finished() { sleep_millis(1); }
    if left.is_finished() {
        right.cancel();
        return Selected.First(left.join());
    }
    left.cancel();
    return Selected.Second(right.join());
}

// A job may suspend and returns zero on success. A nonzero value is the
// application error returned by the group, with the first error winning.
pub interface Work {
    fn run(self, index: usize): async i32;
}

// A group is single-use. The task tree has one leaf per active worker and
// logarithmic depth. No array of detached handles or unbounded job queue.
pub class TaskGroup {
    limit: usize
    work: Work
    cursor: AtomicI64
    status: AtomicI64
    started: AtomicBool

    new(limit: usize, work: Work) {
        assert(limit > 0);
        self.limit = limit;
        self.work = work;
        self.cursor = AtomicI64.new(0);
        self.status = AtomicI64.new(0);
        self.started = AtomicBool.new(false);
    }

    pub cancel(self) { self.status.compare_exchange(0, CANCELLED as i64); }
    pub stopped(self): bool { return self.status.load() != 0; }

    pub run(self, count: usize): async Result<(), i32> {
        if self.started.swap(true) { return Result.Err(ALREADY_STARTED); }
        if count > 9223372036854775807 { return Result.Err(core.time.OUT_OF_RANGE); }
        let workers = if count < self.limit { count } else { self.limit };
        if workers > 0 { self.dispatch(workers, count); }
        let code = self.status.load();
        if code != 0 { return Result.Err(code as i32); }
        return Result.Ok(());
    }

    execute(self, index: usize): async i32 { return self.work.run(index); }

    dispatch(self, workers: usize, count: usize): async {
        if self.stopped() { return; }
        if workers == 1 {
            while !self.stopped() {
                let index = self.cursor.fetch_add(1) as usize;
                if index >= count { return; }
                let task = spawn(self.execute(index));
                if !task.is_finished() { yield_now(); }
                while !task.is_finished() && !self.stopped() { sleep_millis(1); }
                if self.stopped() {
                    task.cancel();
                    return;
                }
                let code = task.join();
                if code != 0 {
                    self.status.compare_exchange(0, code as i64);
                    return;
                }
            }
            return;
        }
        let half = workers / 2;
        let child = spawn(self.dispatch(half, count));
        self.dispatch(workers - half, count);
        child.join();
    }
}
