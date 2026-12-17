class Result {
    pub value: i32;
    new(value: i32) { self.value = value; }
    drop() { println(self.value + 10); }
}

class Counter {
    pub value: i32;
    new(value: i32) { self.value = value; }
    drop() { println(self.value); }
}

fn step(var remaining: i32, fail: bool): Result {
    remaining -= 1;
    let result = Result.new(remaining);
    assert(!fail);
    return result;
}

fn main(): i32 {
    var counter = Counter.new(2);
    let result = step(counter.value, false);
    return result.value + counter.value;
}
