extern "C" fn getchar(): i32;

fn apply(a: i32, b: i32, op: i32): i32 {
    if op == 43 { return a + b; }
    if op == 45 { return a - b; }
    return a * b;
}

fn evaluate(): i32 {
    var stack: Array<i32> = [];
    var depth: usize = 0;
    while true {
        var c: i32 = 0;
        unsafe* { c = getchar(); }
        if c < 0 { break; }
        if c >= 48 && c <= 57 {
            if depth == stack.len() { stack.push(c - 48); }
            else { stack.set(depth, c - 48); }
            depth += 1;
        } else {
            if depth < 2 { return -1; }
            if c != 43 && c != 45 && c != 42 { return -1; }
            let a = stack.at(depth - 2) + 0;
            let b = stack.at(depth - 1) + 0;
            depth -= 1;
            stack.set(depth - 1, apply(a, b, c));
        }
    }
    if depth != 1 { return -1; }
    return stack.at(0) + 0;
}

fn main(): i32 {
    println(evaluate());
    return 0;
}
