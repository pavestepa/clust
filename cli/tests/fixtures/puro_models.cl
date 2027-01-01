use core.bytes.append_range;

class Packet {
    pub id: usize
    pub payload: Array<u8>
    pub ready: bool

    new(id: usize) {
        self.id = id;
        let empty: Array<u8> = [];
        self.payload = empty;
        self.ready = false;
    }

    pub fn replace(var self, bytes: Array<u8>) {
        self.payload = bytes.copy();
    }

    pub fn replace_and_mark(var self, bytes: Array<u8>) {
        self.payload = bytes.copy();
        self.ready = true;
    }

    pub fn first(self): u8 {
        return self.payload[0];
    }
}

fn write(input: Array<u8>, var out: Array<u8>) {
    append_range(out, input.copy(), 0, input.len());
}

unsafe fn import_bytes(src: *u8, count: usize, var out: Array<u8>) {
    assert(count <= 8);
    out.clear();
    out.reserve(count);
    var i: usize = 0;
    while i < count {
        unsafe* { out.push(*(src + i)); }
        i += 1;
    }
}

unsafe fn repeat_byte(src: *u8, count: usize, var out: Array<u8>) {
    out.clear();
    out.reserve(count);
    var i: usize = 0;
    while i < count {
        unsafe* { out.push(*(src + 0)); }
        i += 1;
    }
}

fn main(): i32 {
    let byte: u8 = 5;
    var buffer: Array<u8> = [];
    unsafe* {
        import_bytes(&byte, 1, buffer);
        assert(buffer.len() == 1 && buffer[0] == 5);
        import_bytes(&byte, 0, buffer);
        assert(buffer.len() == 0);
        repeat_byte(&byte, 2, buffer);
        assert(buffer.len() == 2 && buffer[1] == 5);
    }
    var p = Packet.new(1);
    var a: Array<u8> = [];
    a.reserve(23);
    a.push(7);
    a.push(8);
    p.replace(a);
    assert(p.payload.capacity() == 2);
    p.replace(a);
    a[0] = 9;
    assert(p.first() == 7);
    p.replace(a);
    assert(p.first() == 9);
    a.clear();
    a.push(3);
    p.replace(a);
    assert(p.payload.capacity() == 1 && p.first() == 3);
    p.payload.reserve(10);
    p.replace(a);
    assert(p.payload.capacity() == 1);
    a.push(4);
    p.replace_and_mark(a);
    assert(p.ready);
    var out: Array<u8> = [];
    write(p.payload, out);
    assert(out.len() == 2 && out[0] == 3 && out[1] == 4);
    a.clear();
    p.replace(a);
    assert(p.payload.len() == 0 && p.payload.capacity() == 0);
    var rows: Array<Packet> = [];
    rows.push(p);
    rows.push(Packet.new(2));
    var second = rows[1];
    second.replace(out);
    assert(rows[1].first() == 3 && rows[0].ready);
    return 0;
}
