use core.time.{Duration, sleep_for};

class Guard {
    new() {}
    drop() { print(2); }
}

fn wait(): async i32 {
    let guard = Guard.new();
    print(1);
    sleep_for(Duration.new(30000000000));
    print(9);
    return 0;
}

fn main(): async i32 {
    sleep_for(Duration.new(0));
    sleep_for(Duration.new(1));
    sleep_for(Duration.new(1000001));
    let task = spawn(wait());
    yield_now();
    task.cancel();
    return 0;
}
