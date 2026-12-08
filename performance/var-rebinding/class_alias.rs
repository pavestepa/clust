struct Point { x: i64, y: i64 }

fn main() {
    let mut p = Point { x: 1, y: 2 };
    let mut q = Point { x: 3, y: 4 };
    let mut i: i64 = 0;
    while i < 200000000 {
        let mut alias = &mut p;
        alias.x = alias.x.wrapping_add(i);
        alias = &mut q;
        alias.y ^= alias.x.wrapping_add(i);
        i += 1;
    }
    std::process::exit(((p.x ^ q.y) % 251) as i32);
}
