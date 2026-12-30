use core.bytes.{appendRange, matchText, pushText};

class Entry {
    pub key: usize
    pub name: Array<u8>
    pub visible: bool

    new(key: usize) {
        self.key = key;
        let empty: Array<u8> = [];
        self.name = empty;
        self.visible = true;
    }

    pub fn replace(var self, bytes: Array<u8>) {
        self.name = bytes.copy();
    }

    pub fn length(self): usize { return self.name.len(); }
}

fn temporary(input: Array<u8>): usize {
    var row = Entry.new(7);
    row.replace(input);
    return row.length();
}

fn verify(view: Array<u8>, count: usize) {
    assert(view.len() == count);
    var i: usize = 0;
    while i < count {
        assert(view[i] == ((i + 1) % 251) as u8);
        i += 1;
    }
}

fn staged(input: Array<u8>, n: usize) {
    var part: Array<u8> = [];
    part.reserve(n);
    appendRange(part, input, 1, n);
    verify(part, n);
}

fn growing(input: Array<u8>) {
    var part: Array<u8> = [];
    appendRange(part, input, 1, 200);
    appendRange(part, input, 201, 140);
    verify(part, 340);
}

fn observed(bytes: Array<u8>): usize { return bytes.capacity(); }

fn reject(input: Array<u8>): usize {
    var part: Array<u8> = [];
    part.reserve(3);
    appendRange(part, input, 1, 3);
    return observed(part);
}

fn add(var out: Array<u8>, text: str) { pushText(out, text); }

fn digits(var out: Array<u8>, n: usize) {
    if n >= 10 { digits(out, n / 10); }
    out.push(((n % 10) + 48) as u8);
}

fn shifted(var out: Array<u8>, n: usize) {
    if n >= 10 { shifted(out, n / 10); }
    out.push(((n % 10) + 49) as u8);
}

fn decimalChecks() {
    var out: Array<u8> = [];
    digits(out, 10000);
    assert(matchText(out, 0, "10000"));
    out.clear();
    out.reserve(64);
    add(out, "prefix/");
    shifted(out, 123);
    assert(matchText(out, 0, "prefix/234"));
    var n: usize = 0;
    while n <= 10001 {
        out.clear();
        digits(out, n);
        var value: usize = 0;
        var i: usize = 0;
        while i < out.len() {
            assert(out[i] >= 48 && out[i] <= 57);
            value = value * 10 + (out[i] as usize) - 48;
            i += 1;
        }
        assert(i > 0 && (i == 1 || out[0] != 48) && value == n);
        n += 1;
    }
    out.clear();
    digits(out, 18446744073709551615);
    assert(out.len() == 20 && matchText(out, 0, "18446744073709551615"));
}

fn store() {
    var rows: Array<Entry> = [];
    var input: Array<u8> = [];
    var i: usize = 0;
    while i < 80 {
        input.push(i as u8);
        var saved = Entry.new(i);
        saved.replace(input);
        rows.push(saved);
        i += 1;
    }
    i = 0;
    while i < rows.len() {
        let row = rows[i];
        assert(row.name.capacity() == i + 1 && row.name[i] == i as u8);
        i += 1;
    }
    var row1 = rows.at_mut(1);
    row1.name.push(99);
    assert(rows[1].name[0] == 0 && rows[1].name[1] == 1 && rows[1].name[2] == 99);
    var row2 = rows.at_mut(2);
    row2.name.reserve(256);
    assert(rows[2].name[2] == 2 && rows[2].name.capacity() == 256);
    rows[3] = Entry.new(3);
    var row3 = rows.at_mut(3);
    row3.replace(input);
    assert(rows[3].name.len() == 80);
    while input.len() < 128 { input.push(5); }
    var row4 = rows.at_mut(4);
    row4.replace(input);
    assert(rows[4].name.capacity() == 128);
    input.push(6);
    var row5 = rows.at_mut(4);
    row5.replace(input);
    input.clear();
    assert(rows[4].name[128] == 6 && rows[4].name.capacity() == 129);
    var row6 = rows.at_mut(5);
    row6.replace(input);
    assert(rows[5].name.len() == 0 && rows[5].name.capacity() == 0);
}

fn main(): i32 {
    var input: Array<u8> = [];
    var i: usize = 0;
    while i < 400 {
        input.push((i % 251) as u8);
        i += 1;
    }
    assert(temporary(input) == 400);
    staged(input, 0);
    staged(input, 256);
    staged(input, 257);
    growing(input);
    assert(reject(input) == 3);
    decimalChecks();
    store();
    store();
    return 0;
}
