fn select(data: (i64, i64, i64, i64)): i64 { return data.2; }
fn forward(data: (i64, i64, i64, i64)): i64 { return select(data); }
fn main(): i32 {
    let source: (i64, i64, i64, i64) = (100, 200, 300, 400);
    assert(forward(source) == 300);
    return 0;
}
