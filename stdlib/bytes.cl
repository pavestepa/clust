// Bounded byte operations. Source ranges are half open.
pub fn match_text(data: Array<u8>, start: usize, token: str): bool {
    let n = str_byte_len(token);
    if start > data.len() || n > data.len() - start { return false; }
    var i: usize = 0;
    while i < n {
        if data.at(start + i) != str_byte_at(token, i) { return false; }
        i += 1;
    }
    return true;
}

pub fn push_text(var out: Array<u8>, text: str) {
    var i: usize = 0;
    while i < str_byte_len(text) {
        out.push(str_byte_at(text, i));
        i += 1;
    }
}

pub fn append_zeros(var out: Array<u8>, count: usize) {
    var i: usize = 0;
    while i < count {
        out.push(0);
        i += 1;
    }
}

pub fn append_range(var out: Array<u8>, data: Array<u8>, start: usize, count: usize) {
    assert(start <= data.len() && count <= data.len() - start);
    var i: usize = 0;
    while i < count {
        out.push(data.at(start + i) + 0);
        i += 1;
    }
}

pub fn copy_range(var out: Array<u8>, offset: usize, data: Array<u8>, start: usize, count: usize) {
    assert(start <= data.len() && count <= data.len() - start);
    assert(offset <= out.len() && count <= out.len() - offset);
    var i: usize = 0;
    while i < count {
        out.set(offset + i, data.at(start + i) + 0);
        i += 1;
    }
}

pub fn scan_byte(data: Array<u8>, start: usize, byte: u8): usize {
    var i = start;
    while i < data.len() {
        if data.at(i) == byte { return i; }
        i += 1;
    }
    return data.len();
}
