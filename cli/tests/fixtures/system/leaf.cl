// Exercise compiler-generated ABI calls and cleanup without a scheduler.
fn join(a: string, b: string): string { return a + b; }

fn update(value: shared i32, record: shared {a: u64, b: u64, c: u64}) {
    value.edit(v => { v += 2; });
    record.edit(r => { r.a += 1; r.b += 2; r.c += 3; });
}

fn main(): i32 {
    let count = shared 40;
    let row = shared {a: 1u64, b: 2u64, c: 3u64};
    let alias = row;
    let label = join("Cl", "ust");
    let view = label.slice(2, 5);
    update(count, alias);
    assert(row.read(r => r.a == 2 && r.b == 4 && r.c == 6));
    let value = count.read(n => n);
    assert(value == 42);
    assert(join("Cl", view) == label);
    println(label);
    println(value);
    return 0;
}
