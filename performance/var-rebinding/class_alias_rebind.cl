class Point {
    pub x: i64
    pub y: i64
    new(x: i64, y: i64) { self.x = x; self.y = y; }
}

fn main(): i32 {
    var p = Point.new(1, 2);
    var q = Point.new(3, 4);
    var i: i64 = 0;
    while i < 200000000 {
        var alias = p;
        alias.x += i;
        alias = q;
        alias.y ^= alias.x + i;
        i += 1;
    }
    return ((p.x ^ q.y) % 251) as i32;
}
