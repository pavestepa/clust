// The last user of the joined bytes is the destructor on the fault edge.
class Trace {
    pub value: string
    new(value: string) { self.value = value; }
    drop() { println(self.value); }
}

fn joined(a: string, b: string): string { return a + b; }

fn main(): i32 {
    let count = shared 7;
    let trace = Trace.new(joined("dr", "ain"));
    assert(count.read(n => n) == 0);
    return 0;
}
