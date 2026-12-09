use core.vec.{Vec};

fn axpy(var a: Vec<i64>, b: Vec<i64>) {
    var i: usize = 0;
    let n = a.len();
    while i < n {
        let x = a.at(i) + b.at(i) * 3;
        a.set(i, x);
        i += 1;
    }
}

fn main(): i32 {
    var a = Vec<i64>.new();
    var b = Vec<i64>.new();
    var i: usize = 0;
    while i < 4096 { a.push(i as i64); b.push(1); i += 1; }
    var r: usize = 0;
    while r < 100000 { axpy(a, b); r += 1; }
    return (a.at(7) % 100) as i32;
}
