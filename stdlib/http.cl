use core.bytes.{match_text, push_text, scan_byte};

pub fn matches_at(data: Array<u8>, start: usize, token: str): bool {
    return match_text(data, start, token);
}

pub fn append_text(var out: Array<u8>, text: str) {
    push_text(out, text);
}

pub fn append_number(var out: Array<u8>, n: usize) {
    if n >= 10 { append_number(out, n / 10); }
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

pub fn find_byte(data: Array<u8>, start: usize, byte: u8): usize {
    return scan_byte(data, start, byte);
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
pub fn body_length(data: Array<u8>, limit: usize): usize {
    return body_length_prefix(data, data.len(), limit);
}

// A reusable input buffer can contain stale capacity after the header.
pub fn body_length_prefix(data: Array<u8>, used: usize, limit: usize): usize {
    let bad = limit + 1;
    if used > data.len() || used < 4 || !matches_at(data, used - 4, "\r\n\r\n") { return bad; }
    let first = find_byte(data, 0, 13);
    if first < 11 || !matches_at(data, first - 9, " HTTP/1.1\r\n") { return bad; }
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
        if matches_at(data, i, "\r\n") {
            if host && i + 2 == used { return length; }
            return bad;
        }
        let end = find_byte(data, i, 13);
        if !matches_at(data, end, "\r\n") { return bad; }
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

pub fn response_head(var out: Array<u8>, status: usize, size: usize) {
    append_text(out, "HTTP/1.1 ");
    append_number(out, status);
    if status == 200 { append_text(out, " OK"); }
    else if status == 201 { append_text(out, " Created"); }
    else if status == 404 { append_text(out, " Not Found"); }
    else if status == 409 { append_text(out, " Conflict"); }
    else { append_text(out, " Bad Request"); }
    append_text(out, "\r\nContent-Type: application/json\r\nContent-Length: ");
    append_number(out, size);
    append_text(out, "\r\n\r\n");
}
