// The reader thread only touches stdin. It never uses the event's JSON arena.
extern "C" {
    fn lsp_byte(): i32;
    fn lsp_encode(id: i32): i64;
    fn lsp_write(header: Array<u8>);
}

fn header_byte(): i32 { unsafe* { return lsp_byte(); } }

pub extern "C" fn clust_read_length(): i64 {
    let key = "content-length:";
    var length: i64 = -1;
    var remaining = 8192;
    while remaining > 0 {
        var index: usize = 0;
        var matches = true;
        var digits = false;
        var trailing = false;
        var value: i64 = 0;
        var c = header_byte();
        while c != 10 && c != 13 {
            if c < 0 || remaining <= 0 { return -1; }
            remaining -= 1;
            if index < key.len() {
                if c >= 65 && c <= 90 { c += 32; }
                if c != key.byte_at(index) as i32 { matches = false; }
            } else if matches {
                if c == 32 || c == 9 { trailing = digits; }
                else {
                    if trailing || c < 48 || c > 57 { return -1; }
                    digits = true;
                    value = value * 10 + (c - 48) as i64;
                    if value > 67108864 { return -1; }
                }
            }
            index += 1;
            c = header_byte();
        }
        if c == 13 && header_byte() != 10 { return -1; }
        if index == 0 { return length; }
        if matches && index >= key.len() {
            if !digits || length >= 0 { return -1; }
            length = value;
        }
    }
    return -1;
}

pub fn send(id: i32) {
    var header: Array<u8> = [];
    let key = "Content-Length: ";
    var i: usize = 0;
    while i < key.len() { header.push(key.byte_at(i)); i += 1; }
    var length: i64 = 0;
    unsafe* { length = lsp_encode(id); }
    var divisor: i64 = 1;
    while length / divisor >= 10 { divisor *= 10; }
    while divisor > 0 {
        header.push((length / divisor % 10 + 48) as u8);
        divisor /= 10;
    }
    header.push(13);
    header.push(10);
    header.push(13);
    header.push(10);
    unsafe* { lsp_write(header); }
}
