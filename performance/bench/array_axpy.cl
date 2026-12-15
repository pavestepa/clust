fn axpy(var a: Array<i64>, b: Array<i64>) {
    var i: usize = 0;
    let n = a.len();
    while i < n {
        let next = a[i] + b[i] * 3;
        a[i] = next;
        i += 1;
    }
}

fn main(): i32 {
    var a: Array<i64> = [];
    var b: Array<i64> = [];
    var i: usize = 0;
    while i < 4096 {
        a.push(i as i64);
        b.push(1);
        i += 1;
    }
    var r: usize = 0;
    while r < 100000 {
        axpy(a, b);
        r += 1;
    }
    var sum: i64 = 0;
    i = 0;
    while i < a.len() {
        sum += a[i];
        i += 1;
    }
    println(sum);
    return 0;
}
