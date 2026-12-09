fn mix(var a: {i64; 64}, var b: {i64; 64}) {
    var k: usize = 0;
    while k < 64 { a[k] = a[k] + b[k]; b[k] = b[k] ^ (a[k] >> 3); k += 1; }
}

fn main(): i32 {
    let row: {i64; 64} = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    var v: {{i64; 64}; 64} = {row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row, row};
    var r: usize = 0;
    while r < 64 { var c: usize = 0; while c < 64 { v[r][c] = (r * 64 + c) as i64; c += 1; } r += 1; }
    var n: usize = 0;
    while n < 2000000 {
        let i = (n * 7) % 64;
        let j = (i + 1 + n % 63) % 64;
        var t = v[j]; mix(v[i], t); v[j] = t;
        n += 1;
    }
    var s: i64 = 0;
    r = 0;
    while r < 64 { s = s ^ v[r][r]; r += 1; }
    return (s % 251) as i32;
}
