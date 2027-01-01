use core.task.{timeout, deadline, select, Selected, TIMED_OUT};
use core.sync.Channel;
use core.result.Result;
use core.time.{Duration, Instant};

class Trace {
    id: i32
    new(id: i32) { self.id = id; }
    drop() { println(self.id); }
}

fn slow(id: i32): async i32 {
    let owned = Trace.new(id);
    sleep_millis(30000);
    return 99;
}

fn quick(n: i32): async i32 { yield_now(); return n; }
fn flag(): async bool { return true; }

fn waiting(queue: Channel<i32>): async i32 {
    return core.result.unwrap_or(queue.receive(), 0);
}

fn main(): async i32 {
    let delayed = spawn(slow(1));
    let ready = spawn(flag());
    match select(delayed, ready) {
        Selected.First(n) => { assert(false); },
        Selected.Second(ok) => { assert(ok); },
    };
    println(10);

    let one = spawn(quick(1));
    let two = spawn(quick(2));
    while !one.is_finished() || !two.is_finished() { yield_now(); }
    assert(one.is_finished());
    match select(one, two) {
        Selected.First(value) => { assert(value == 1); },
        Selected.Second(value) => { assert(false); },
    };

    let successful = spawn(quick(42));
    assert(core.result.unwrap_or(timeout(successful, Duration.new(1000000000)), 0) == 42);
    let expired = spawn(slow(2));
    match deadline(expired, Instant.new(0)) {
        Result.Ok(value) => { assert(false); },
        Result.Err(code) => { assert(code == TIMED_OUT); },
    };
    println(20);

    let queue = Channel<i32>.new(1);
    let pending = spawn(waiting(queue));
    match timeout(pending, Duration.new(3000000)) {
        Result.Ok(value) => { assert(false); },
        Result.Err(code) => { assert(code == TIMED_OUT); },
    };
    queue.send(7);
    let receiver = spawn(waiting(queue));
    let other = spawn(slow(3));
    match select(receiver, other) {
        Selected.First(n) => { assert(n == 7); },
        Selected.Second(n) => { assert(false); },
    };
    println(30);

    let overflow = spawn(slow(4));
    let max: u64 = 18446744073709551615;
    match timeout(overflow, Duration.new(max)) {
        Result.Ok(value) => { assert(false); },
        Result.Err(code) => { assert(code == core.time.OUT_OF_RANGE); },
    };
    println(40);
    return 0;
}
