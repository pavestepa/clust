class Frame {
    pub id: usize
    pub data: Array<u8>
    pub active: bool

    new() {
        self.id = 1;
        let empty: Array<u8> = [];
        self.data = empty;
        self.active = true;
    }

    pub fn replace(var self, bytes: Array<u8>) {
        self.data = bytes.copy();
    }
}

fn save(var packet: Frame, bytes: Array<u8>) {
    packet.replace(bytes);
}

fn process(var packet: Frame, bytes: Array<u8>) {
    save(packet, bytes);
}

fn check(bytes: Array<u8>, count: usize) {
    assert(bytes.len() == count);
    var i: usize = 0;
    while i < count {
        assert(bytes[i] == (i % 251) as u8);
        i += 1;
    }
}

fn read(packet: Frame, count: usize) {
    assert(packet.active && packet.id == 1);
    check(packet.data, count);
}

fn scoped(bytes: Array<u8>) {
    var p = Frame.new();
    process(p, bytes);
    read(p, bytes.len());
    let empty: Array<u8> = [];
    process(p, empty);
    read(p, 0);
    process(p, bytes);
    read(p, bytes.len());
}

fn fill(var bytes: Array<u8>, count: usize) {
    var i: usize = 0;
    while i < count {
        bytes.push((i % 251) as u8);
        i += 1;
    }
}

fn enlarge(var bytes: Array<u8>, size: usize) {
    bytes.reserve(size);
}

fn grow(count: usize) {
    var scratch: Array<u8> = [];
    fill(scratch, count);
    check(scratch, count);
    enlarge(scratch, 1024);
    check(scratch, count);
}

class Seeded {
    pub data: Array<u8>

    new(bytes: Array<u8>) {
        self.data = bytes.copy();
    }

    pub fn append(var self, count: usize) {
        check(self.data, count);
        self.data.push((count % 251) as u8);
        check(self.data, count + 1);
    }
}

// A proven local can already own memory when its constructor returns.
// Binding a stack buffer must leave a populated descriptor untouched.
fn initialized(bytes: Array<u8>) {
    var p = Seeded.new(bytes);
    p.append(bytes.len());
    check(bytes, bytes.len());
}

fn observed(p: Frame): usize { return p.data.capacity(); }
fn indirect(p: Frame): usize { return observed(p); }

fn visible_capacity(bytes: Array<u8>): usize {
    var p = Frame.new();
    process(p, bytes);
    return indirect(p);
}

interface Metric {
    fn measure(self, p: Frame): usize;
}

class Length: Metric {
    new() {}
    pub fn measure(self, p: Frame): usize { return p.data.len(); }
}

class Capacity: Metric {
    new() {}
    pub fn measure(self, p: Frame): usize { return indirect(p); }
}

class Reader {
    metric: Metric

    new(by_capacity: bool) {
        if by_capacity { self.metric = Capacity.new(); }
        else { self.metric = Length.new(); }
    }

    // Just one target of the dynamic call observes capacity.
    pub fn mixed(self, bytes: Array<u8>): usize {
        var p = Frame.new();
        process(p, bytes);
        return self.metric.measure(p);
    }
}

fn retained(bytes: Array<u8>): Frame {
    var p = Frame.new();
    process(p, bytes);
    return p;
}

fn recursive(p: Frame, depth: usize): usize {
    if depth == 0 { return p.data.len(); }
    return recursive(p, depth - 1);
}

fn cycle(bytes: Array<u8>): usize {
    var p = Frame.new();
    process(p, bytes);
    return recursive(p, 2);
}

fn exercise(count: usize) {
    var data: Array<u8> = [];
    fill(data, count);
    scoped(data);
    grow(count);
    initialized(data);
    assert(visible_capacity(data) == count);
    assert(cycle(data) == count);
    let length = Reader.new(false);
    let capacity = Reader.new(true);
    assert(length.mixed(data) == count);
    assert(capacity.mixed(data) == count);
    let p = retained(data);
    data.clear();
    read(p, count);
}

fn main(): i32 {
    exercise(0);
    exercise(1);
    exercise(255);
    exercise(256);
    exercise(257);
    exercise(513);
    return 0;
}
