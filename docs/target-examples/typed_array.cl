fn main(): i32 {
    var a: Array<i32> = [2, 4];
    a.push(7);
    var b = a;
    b.set(0, 3);
    var c = a.copy();
    c.set(0, 9);
    assert(c[0] == 9);
    return a[0] + a[1] + a[2];
}
