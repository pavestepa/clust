interface Read {
    call(self): i32;
}
fn make(value: i32): dyn Read {
    return () => i32 { return value; };
}
fn main(): i32 {
    let offset = 3;
    let add = (value: i32) => i32 { return value + offset; };
    var count = 0;
    var next = var () => i32 { count += 1; return count; };
    assert(next() == 1);
    assert(next() == 2);
    let saved = make(4);
    return add(saved());
}
