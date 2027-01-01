use core.bytes.{push_text, append_zeros, match_text};

class Samples {
    pub data: Array<u32>
    pub channel: u16
    new() {
        let empty: Array<u32> = [];
        self.data = empty;
        self.channel = 0;
    }
    pub fn replace(var self, values: Array<u32>) { self.data = values.copy(); }
    pub fn select(var self, k: u16) { self.channel = k; }
    pub fn last(self): u32 { return self.data[self.data.len() - 1]; }
}

class Pair {
    pub a: Array<u8>
    pub b: Array<u8>
    new() {
        let left: Array<u8> = [];
        let right: Array<u8> = [];
        self.a = left;
        self.b = right;
    }
    pub fn left(var self, bytes: Array<u8>) { self.a = bytes.copy(); }
    pub fn right(var self, bytes: Array<u8>) { self.b = bytes.copy(); }
}

fn inspect(p: Pair, n: usize) {
    assert(p.a.len() == n && p.b.len() == 1 && p.b[0] == 29);
    assert(p.a[0] == 7 && p.a[n - 1] == 7);
}

fn independent(bytes: Array<u8>) {
    var p = Pair.new();
    let b: Array<u8> = [29];
    p.left(bytes);
    p.right(b);
    inspect(p, bytes.len());
}

fn visible(p: Pair): usize { return p.b.capacity(); }

fn reject_sibling(bytes: Array<u8>): usize {
    var p = Pair.new();
    p.left(bytes);
    p.right(bytes);
    return visible(p);
}

fn verify(input: Array<u8>, count: usize) {
    assert(input.len() == count + 3 && input[0] == 97 && input[1] == 98 && input[2] == 99);
    if count != 0 { assert(input[count + 2] == 0); }
}

fn builder(n: usize) {
    var buffer: Array<u8> = [];
    push_text(buffer, "abc");
    append_zeros(buffer, n);
    verify(buffer, n);
}

fn inner(var dst: Array<u8>, label: str) { push_text(dst, label); }
fn outer(var dst: Array<u8>, label: str) { inner(dst, label); }
fn digits32(var out: Array<u8>, n: u32) {
    if n >= 10 { digits32(out, n / 10); }
    out.push(((n % 10) + 48) as u8);
}
fn alternate(var out: Array<u8>, n: u32) {
    if n >= 10 { alternate(out, n / 10); }
    out.push(((n % 10) + 49) as u8);
}

class Flags {
    pub data: Array<bool>
    new() {
        let empty: Array<bool> = [];
        self.data = empty;
    }
    pub fn replace(var self, input: Array<bool>) { self.data = input.copy(); }
}

fn main(): i32 {
    var s = Samples.new();
    var values: Array<u32> = [65536, 4294967295, 12];
    s.replace(values);
    s.replace(values);
    s.select(65535);
    s.select(65535);
    values[2] = 0;
    assert(s.last() == 12 && s.channel == 65535 && s.data[1] == 4294967295);
    values.clear();
    values.push(65537);
    s.replace(values);
    assert(s.data.capacity() == 1 && s.last() == 65537);
    values.clear();
    s.replace(values);
    assert(s.data.capacity() == 0);
    var bytes: Array<u8> = [7];
    independent(bytes);
    while bytes.len() < 513 { bytes.push(7); }
    independent(bytes);
    assert(reject_sibling(bytes) == 513);
    builder(0);
    builder(253);
    builder(254);
    builder(600);
    var out: Array<u8> = [];
    out.reserve(64);
    outer(out, "text");
    digits32(out, 9999);
    digits32(out, 4294967295);
    alternate(out, 1);
    assert(match_text(out, 0, "text999942949672952"));
    var flags = Flags.new();
    let options: Array<bool> = [true, false];
    flags.replace(options);
    assert(flags.data[0] && !flags.data[1]);
    return 0;
}
