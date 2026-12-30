class Stored {
    pub data: Array<u8>
    new() {
        let empty: Array<u8> = [];
        self.data = empty;
    }
    pub fn replace(var self, bytes: Array<u8>) { self.data = bytes.copy(); }
}

fn persist() {
    var rows: Array<Stored> = [];
    let bytes: Array<u8> = [7, 9];
    var i: usize = 0;
    while i < 80 {
        var row = Stored.new();
        row.replace(bytes);
        rows.push(row);
        i += 1;
    }
    var first = rows.at_mut(0);
    first.data.reserve(512);
    assert(first.data[0] == 7 && first.data[1] == 9);
    assert(rows[79].data.capacity() == 2);
}

fn main(): i32 {
    persist();
    persist();
    return 0;
}
