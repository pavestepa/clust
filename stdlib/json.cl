pub fn space(data: Array<u8>, start: usize): usize {
    var i = start;
    while i < data.len() {
        let c = data.at(i) + 0;
        if c != 32 && c != 9 && c != 10 && c != 13 { return i; }
        i += 1;
    }
    return i;
}

// Return the first byte after a JSON string or zero on invalid input.
// Keep escapes in the source so a validated token can be emitted verbatim.
fn hex4(data: Array<u8>, start: usize): usize {
    if start + 4 > data.len() { return 65536; }
    var n: usize = 0;
    var i = start;
    while i < start + 4 {
        let c = data.at(i) as usize;
        n = n * 16;
        if c >= 48 && c <= 57 { n += c - 48; }
        else if c >= 65 && c <= 70 { n += c - 55; }
        else if c >= 97 && c <= 102 { n += c - 87; }
        else { return 65536; }
        i += 1;
    }
    return n;
}

pub fn string_end(data: Array<u8>, start: usize): usize {
    if start >= data.len() || data.at(start) != 34 { return 0; }
    var i = start + 1;
    while i < data.len() {
        let c = data.at(i) + 0;
        i += 1;
        if c == 34 { return i; }
        if c < 32 { return 0; }
        if c == 92 {
            if i == data.len() { return 0; }
            let e = data.at(i) + 0;
            i += 1;
            if e == 117 {
                let code = hex4(data, i);
                if code > 65535 || (code >= 56320 && code <= 57343) { return 0; }
                i += 4;
                if code >= 55296 && code <= 56319 {
                    if i + 6 > data.len() || data.at(i) != 92 || data.at(i + 1) != 117 { return 0; }
                    let low = hex4(data, i + 2);
                    if low < 56320 || low > 57343 { return 0; }
                    i += 6;
                }
            } else if e != 34 && e != 47 && e != 92 && e != 98 && e != 102 && e != 110 && e != 114 && e != 116 { return 0; }
        } else if c >= 128 {
            if c < 194 || c > 244 || i == data.len() { return 0; }
            let first = data.at(i) + 0;
            if (c == 224 && first < 160) || (c == 237 && first > 159) || (c == 240 && first < 144) || (c == 244 && first > 143) { return 0; }
            var count: usize = 1;
            if c >= 224 { count = 2; }
            if c >= 240 { count = 3; }
            while count > 0 {
                if i == data.len() || data.at(i) < 128 || data.at(i) > 191 { return 0; }
                i += 1;
                count -= 1;
            }
        }
    }
    return 0;
}

// A single-member object with a literal ASCII key. Zero denotes failure.
pub fn member(data: Array<u8>, key: str): usize {
    let start = space(data, 0);
    if start >= data.len() || data.at(start) != 123 { return 0; }
    let quote = space(data, start + 1);
    let end = string_end(data, quote);
    if end == 0 || end - quote != str_byte_len(key) + 2 { return 0; }
    var j: usize = 0;
    while j < str_byte_len(key) {
        if data.at(quote + 1 + j) != str_byte_at(key, j) { return 0; }
        j += 1;
    }
    let colon = space(data, end);
    if colon >= data.len() || data.at(colon) != 58 { return 0; }
    return space(data, colon + 1);
}

pub fn object_end(data: Array<u8>, after: usize): bool {
    let i = space(data, after);
    return i < data.len() && data.at(i) == 125 && space(data, i + 1) == data.len();
}
