interface Read<T: Copy> {
    fn read(self): T;
}

class A<T: Copy>: Read<T> {
    value: T
    new(value: T) { self.value = value; }
    pub fn read(self): T { return self.value; }
}

class B: Read<u8> {
    new() {}
    pub fn read(self): u8 { return 3; }
}

fn make(): Read<i32> { return A<i32>.new(7); }
fn small(): Read<u8> { return B.new(); }

fn main(): i32 {
    let a = make();
    let b = small();
    return a.read() + b.read() as i32;
}
