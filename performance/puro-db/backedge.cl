use core.option.Option;

extern "C" fn getchar(): i32;

class Parent {
    pub value: u64
    child: Option<Child>
    new(n: u64) {
        self.value = n;
        self.child = Option.None;
    }
    pub fn attach(var self) {
        self.child = Option.Some(Child.new(self));
    }
    pub fn read(self): u64 {
        return match self.child {
            Option.Some(child) => child.read(),
            Option.None => 0,
        };
    }
}

class Child {
    parent: weak Parent
    new(owner: weak Parent) { self.parent = owner; }
    pub fn read(self): u64 {
        return match self.parent.with<u64>(value) {
            Option.Some(n) => n,
            Option.None => 0,
        };
    }
}

fn value(p: Parent): u64 { return p.value; }

fn visit(n: u64): u64 {
    var p = Parent.new(n);
    p.attach();
    return p.read();
}

fn main(): i32 {
    var x: u64 = 0;
    unsafe* { x = (getchar() as u8) as u64; }
    var i: usize = 0;
    var total: u64 = 0;
    while i < 300001 {
        x = (x * 1664525 + 1013904223) % 4294967296;
        total += visit(x);
        i += 1;
    }
    println(total);
    return 0;
}
