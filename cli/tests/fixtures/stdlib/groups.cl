use core.task.{TaskGroup, Work, CANCELLED, ALREADY_STARTED};
use core.result.Result;
use core.sync.AtomicI64;

class Batch: Work {
    active: AtomicI64
    seen: AtomicI64

    new() {
        self.active = AtomicI64.new(0);
        self.seen = AtomicI64.new(0);
    }

    pub fn run(self, index: usize): async i32 {
        assert(self.active.fetch_add(1) < 3);
        let bit: i64 = 1;
        let mask = bit << (index as i64);
        assert((self.seen.fetch_or(mask) & mask) == 0);
        sleep_millis(1);
        assert(self.active.fetch_sub(1) > 0);
        return 0;
    }

    drop() {
        assert(self.active.load() == 0);
        assert(self.seen.load() == 65535);
        println(16);
    }
}

class Failure: Work {
    new() {}
    pub fn run(self, index: usize): async i32 {
        if index == 1 { sleep_millis(3); return 17; }
        sleep_millis(30000);
        return 0;
    }
}

fn start(group: TaskGroup): async i32 {
    return match group.run(1) { Result.Err(code) => code, Result.Ok(_) => 1, };
}

fn main(): async i32 {
    let batch = TaskGroup.new(3, Batch.new());
    assert(core.result.is_ok(batch.run(16)));
    match batch.run(2) {
        Result.Err(code) => { assert(code == ALREADY_STARTED); },
        Result.Ok(_) => { assert(false); },
    };

    let zero = TaskGroup.new(1, Failure.new());
    assert(core.result.is_ok(zero.run(0)));
    let failed = TaskGroup.new(3, Failure.new());
    match failed.run(6) {
        Result.Err(code) => { assert(code == 17); },
        Result.Ok(_) => { assert(false); },
    };

    let stopped = TaskGroup.new(1, Failure.new());
    let owner = spawn(start(stopped));
    sleep_millis(3);
    stopped.cancel();
    stopped.cancel();
    assert(owner.join() == CANCELLED);
    assert(stopped.stopped());
    return 0;
}
