struct Point {
    x: i64,
    y: i64,
}

fn step(p: &mut Point, i: i64) {
    p.x += i;
    p.y ^= p.x;
}

fn main() {
    let mut p = Point { x: 1, y: 2 };
    for i in 0..400_000_000 {
        step(&mut p, i);
    }
    std::process::exit(((p.x ^ p.y) % 251) as i32);
}
