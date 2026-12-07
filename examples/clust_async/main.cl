use core.time.{sleep, yield_now};

fn produce(value: i32): async i32 {
    yield_now();
    sleep(1);
    return value;
}

fn main(): async i32 {
    let first: Task<i32> = spawn(produce(7));
    let second = spawn(produce(5));
    return first.join() + second.join();
}
