class Result {
    pub value: usize;
    new(value: usize) { self.value = value; }
}

fn step(var remaining: usize): Result {
    remaining -= 1;
    return Result.new(remaining);
}

fn main(): i32 {
    var remaining: usize = 2;
    let result = step(remaining);
    return (result.value + remaining) as i32;
}
