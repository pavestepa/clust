class Guard {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { print(self.id); }
}

fn leaf(): async i32 {
    let guard = Guard.new(1);
    sleepMillis(30000);
    return 0;
}

fn branch(): async i32 {
    let guard = Guard.new(2);
    let task = spawn(leaf());
    yieldNow();
    return 42;
}

fn pair(): async (i32, bool) {
    yieldNow();
    return (3, true);
}

fn main(): async i32 {
    let task = spawn(branch());
    let result = task.join();
    let child = spawn(pair());
    let data = child.join();
    assert(result == 42 && data.1);
    println(data.0);
    return 0;
}
