// An erased base view must not hide complete-object cleanup from the proof.
class Base {
    pub bytes: Array<u8>
    pub flag: bool
    new() { let empty: Array<u8> = []; self.bytes = empty; self.flag = false; }
    pub fn replace(var self, bytes: Array<u8>) { self.bytes = bytes.copy(); }
    pub fn set_flag(var self, value: bool) { self.flag = value; }
}

class Child: Base {
    new() { super.new(); }
    drop() { assert(self.bytes.len() == 2 && self.flag); }
}

class Source {
    pub bytes: Array<u8>
    new(bytes: Array<u8>) { self.bytes = bytes.copy(); }
    pub fn load(self, var item: Base) {
        item.replace(self.bytes);
        item.set_flag(true);
    }
}

fn inherited(source: Source, bytes: Array<u8>, var item: Base) {
    source.load(item);
    item.replace(bytes);
}

fn main(): i32 {
    let a: Array<u8> = [1, 2, 3];
    let b: Array<u8> = [4, 5];
    let source = Source.new(a);
    var item = Child.new();
    inherited(source, b, item);
    return 0;
}
