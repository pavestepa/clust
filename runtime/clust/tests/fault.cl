class Guard {
    pub id: i32
    new(id: i32) { self.id = id; }
    drop() { print(self.id); }
}

fn fail(n: i32): i32 {
    var i = 0;
    while i < n { i += 1; }
    assert(i == 0);
    return i;
}

fn child(): async i32 {
    let guard = Guard.new(1);
    yield_now();
    return fail(3);
}

fn main(): async i32 {
    let guard = Guard.new(2);
    let task = spawn(child());
    return task.join();
}
