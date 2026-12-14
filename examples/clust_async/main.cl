use core.time.{sleep, yield_now};

fn produce(value: i32, completed: shared i32): async i32 {
    yield_now();
    sleep(1);
    completed.edit(n => { n += 1; });
    return value;
}

fn main(): async i32 {
    let completed = shared 0;
    let first: Task<i32> = spawn(produce(7, completed));
    let second = spawn(produce(5, completed));
    let total = first.join() + second.join();
    assert(completed.read(n => n) == 2);
    return total;
}
