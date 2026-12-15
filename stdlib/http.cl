use core.bytes.{matchText, pushText};

pub fn matchesAt(data: Array<u8>, start: usize, token: str): bool {
    return matchText(data, start, token);
}

pub fn appendText(var out: Array<u8>, text: str) {
    pushText(out, text);
}

pub fn appendNumber(var out: Array<u8>, n: usize) {
    if n >= 10 { appendNumber(out, n / 10); }
    out.push(((n % 10) + 48) as u8);
}

// A sentinel one above limit reports an empty, invalid or oversized decimal.
pub fn decimal(data: Array<u8>, start: usize, end: usize, limit: usize): usize {
    assert(limit < 1000000000);
    if end > data.len() || end <= start { return limit + 1; }
    var n: usize = 0;
    var i = start;
    while i < end {
        let c = data.at(i) as usize;
        if c < 48 || c > 57 { return limit + 1; }
        n = n * 10 + c - 48;
        if n > limit { return limit + 1; }
        i += 1;
    }
    return n;
}

pub fn findByte(data: Array<u8>, start: usize, byte: u8): usize {
    var i = start;
    while i < data.len() {
        if data.at(i) == byte { return i; }
        i += 1;
    }
    return data.len();
}

fn field(data: Array<u8>, start: usize, end: usize, key: str): bool {
    if end - start != str_byte_len(key) { return false; }
    var i = start;
    while i < end {
        var c = data.at(i) + 0;
        if c >= 65 && c <= 90 { c += 32; }
        if c != str_byte_at(key, i - start) { return false; }
        i += 1;
    }
    return true;
}

// The input must contain exactly the header, including the final empty line.
// Reject ambiguous framing. Chunked transfer coding is outside this profile.
pub fn bodyLength(data: Array<u8>, limit: usize): usize {
    return bodyLengthPrefix(data, data.len(), limit);
}

// A reusable input buffer can contain stale capacity after the header.
pub fn bodyLengthPrefix(data: Array<u8>, used: usize, limit: usize): usize {
    let bad = limit + 1;
    if used > data.len() || used < 4 || !matchesAt(data, used - 4, "\r\n\r\n") { return bad; }
    let first = findByte(data, 0, 13);
    if first < 11 || !matchesAt(data, first - 9, " HTTP/1.1\r\n") { return bad; }
    var cursor: usize = 0;
    while cursor < first {
        let c = data.at(cursor) + 0;
        if c < 32 || c == 127 { return bad; }
        cursor += 1;
    }
    var i = first + 2;
    var length: usize = 0;
    var seen = false;
    var host = false;
    while i < used {
        if matchesAt(data, i, "\r\n") {
            if host && i + 2 == used { return length; }
            return bad;
        }
        let end = findByte(data, i, 13);
        if !matchesAt(data, end, "\r\n") { return bad; }
        var colon = i;
        while colon < end && data.at(colon) != 58 {
            let c = data.at(colon) + 0;
            if c != 45 && !(c >= 65 && c <= 90) && !(c >= 97 && c <= 122) && !(c >= 48 && c <= 57) { return bad; }
            colon += 1;
        }
        if colon == end || colon == i { return bad; }
        var start = colon + 1;
        while start < end && (data.at(start) == 32 || data.at(start) == 9) { start += 1; }
        var v = start;
        while v < end {
            let b = data.at(v) + 0;
            if (b < 32 && b != 9) || b == 127 { return bad; }
            v += 1;
        }
        var stop = end;
        while stop > start && (data.at(stop - 1) == 32 || data.at(stop - 1) == 9) { stop -= 1; }
        if field(data, i, colon, "transfer-encoding") { return bad; }
        if field(data, i, colon, "host") {
            if host || start == stop { return bad; }
            host = true;
        }
        if field(data, i, colon, "content-length") {
            if seen { return bad; }
            seen = true;
            length = decimal(data, start, stop, limit);
            if length > limit { return bad; }
        }
        i = end + 2;
    }
    return bad;
}

pub fn responseHead(var out: Array<u8>, status: usize, size: usize) {
    appendText(out, "HTTP/1.1 ");
    appendNumber(out, status);
    if status == 200 { appendText(out, " OK"); }
    else if status == 201 { appendText(out, " Created"); }
    else if status == 404 { appendText(out, " Not Found"); }
    else if status == 409 { appendText(out, " Conflict"); }
    else { appendText(out, " Bad Request"); }
    appendText(out, "\r\nContent-Type: application/json\r\nContent-Length: ");
    appendNumber(out, size);
    appendText(out, "\r\n\r\n");
}
