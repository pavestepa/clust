use core.task.{TaskGroup, Work};
use core.sync.Channel;
use core.result.Result;

class Resource {
    id: i32

    new(id: i32) { self.id = id; }
    drop() { println(self.id); }
}

class Pipeline: Work {
    queue: Channel<Resource>

    new() { self.queue = Channel<Resource>.new(1); }

    pub fn run(self, index: usize): async i32 {
        if index == 0 {
            self.queue.send(Resource.new(1));
            self.queue.send(Resource.new(2));
            return 1;
        }
        while self.queue.len() == 0 { yield_now(); }
        yield_now();
        return 17;
    }
}

fn leaf(): async i32 {
    let owned = Resource.new(4);
    sleep_millis(30000);
    return 0;
}

class Branch: Work {
    new() {}
    pub fn run(self, index: usize): async i32 {
        let grandchild = spawn(leaf());
        yield_now();
        return 0;
    }
}

fn pipeline(): async {
    let group = TaskGroup.new(2, Pipeline.new());
    match group.run(2) {
        Result.Ok(_) => { assert(false); },
        Result.Err(code) => { assert(code == 17); },
    };
    println(3);
}

fn main(): async i32 {
    pipeline();
    let group = TaskGroup.new(1, Branch.new());
    assert(core.result.is_ok(group.run(1)));
    println(5);
    return 0;
}
