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

// HTTP/1.1 over a single request/response connection.
use core.string.String;
use core.result.Result;
use core.net.{Stream, Listener, dial_host};
use core.sync.AtomicBool;
use core.url.Url;
use core.utf8.{encode, decode_range};
use core.bytes.append_range;

pub const BAD_MESSAGE: i32 = -29;
pub const TOO_LARGE: i32 = -30;
pub const BAD_STATE: i32 = -31;
pub const CHUNKED: i64 = -1;
const HEADER_LIMIT: usize = 32768;
const FIELD_LIMIT: usize = 100;
const FIXED: i32 = 1;
const CHUNKS: i32 = 2;
const UNTIL_EOF: i32 = 3;
const FINISHED: i32 = 4;

fn token_byte(c: u8): bool {
    if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) { return true; }
    return c == 33 || c == 35 || c == 36 || c == 37 || c == 38 || c == 39 || c == 42 ||
        c == 43 || c == 45 || c == 46 || c == 94 || c == 95 || c == 96 || c == 124 || c == 126;
}

fn token(text: String): bool {
    if text.len() == 0 { return false; }
    var i: usize = 0;
    while i < text.len() {
        if !token_byte(text.at(i)) { return false; }
        i += 1;
    }
    return true;
}

fn visible(text: String): bool {
    var i: usize = 0;
    while i < text.len() {
        let c = text.at(i);
        if (c < 32 && c != 9) || c == 127 { return false; }
        i += 1;
    }
    return true;
}

fn equal_ascii(a: String, b: str): bool {
    if a.len() != str_byte_len(b) { return false; }
    var i: usize = 0;
    while i < a.len() {
        var c = a.at(i) + 0;
        var d = str_byte_at(b, i);
        if c >= 65 && c <= 90 { c += 32; }
        if d >= 65 && d <= 90 { d += 32; }
        if c != d { return false; }
        i += 1;
    }
    return true;
}

pub class Headers {
    names: Array<String>
    values: Array<String>

    new() {
        let names: Array<String> = [];
        let values: Array<String> = [];
        self.names = names;
        self.values = values;
    }

    pub len(self): usize { return self.names.len(); }
    pub name(self, i: usize): String { return self.names.at(i).clone(); }
    pub value(self, i: usize): String { return self.values.at(i).clone(); }

    pub add(var self, name: String, value: String): Result<(), i32> {
        if self.len() >= FIELD_LIMIT { return Result.Err(TOO_LARGE); }
        if !token(name) || !visible(value) { return Result.Err(BAD_MESSAGE); }
        self.names.push(name);
        self.values.push(value);
        return Result.Ok(());
    }

    pub count(self, name: str): usize {
        var n: usize = 0;
        var i: usize = 0;
        while i < self.len() {
            if equal_ascii(self.names.at(i), name) { n += 1; }
            i += 1;
        }
        return n;
    }

    pub get(self, name: str): Result<String, i32> {
        var i: usize = 0;
        while i < self.len() {
            if equal_ascii(self.names.at(i), name) { return Result.Ok(self.value(i)); }
            i += 1;
        }
        return Result.Err(-2);
    }
}

fn add_line(var headers: Headers, data: Array<u8>, start: usize, end: usize): i32 {
    var colon = start;
    while colon < end && data.at(colon) != 58 { colon += 1; }
    if colon == end || colon == start { return BAD_MESSAGE; }
    let name = match decode_range(data, start, colon) {
        Result.Ok(value) => value,
        Result.Err(_) => { return BAD_MESSAGE; },
    };
    var first = colon + 1;
    var last = end;
    while first < end && (data.at(first) == 32 || data.at(first) == 9) { first += 1; }
    while last > first && (data.at(last - 1) == 32 || data.at(last - 1) == 9) { last -= 1; }
    let value = match decode_range(data, first, last) {
        Result.Ok(text) => text,
        Result.Err(_) => { return BAD_MESSAGE; },
    };
    return match headers.add(name, value) { Result.Ok(_) => 0, Result.Err(e) => e, };
}

fn content_length(text: String): i64 {
    if text.len() == 0 { return BAD_MESSAGE as i64; }
    var n: i64 = 0;
    var i: usize = 0;
    while i < text.len() {
        let c = text.at(i);
        if c < 48 || c > 57 { return BAD_MESSAGE as i64; }
        let d = (c - 48) as i64;
        if n > (9223372036854775807 - d) / 10 { return TOO_LARGE as i64; }
        n = n * 10 + d;
        i += 1;
    }
    return n;
}

pub class Head {
    pub method: String
    pub target: String
    pub status: usize
    pub headers: Headers
    pub length: i64

    new(method: String, target: String, status: usize, headers: Headers, length: i64) {
        self.method = method;
        self.target = target;
        self.status = status;
        self.headers = headers;
        self.length = length;
    }

    pub path(self): Result<String, i32> { return core.url.target_path(self.target); }
    pub query(self): Result<core.url.Query, i32> { return core.url.target_query(self.target); }
}

fn parse_fields(data: Array<u8>, first: usize): Result<Headers, i32> {
    var headers = Headers.new();
    var i = first;
    while i < data.len() {
        let end = scan_byte(data, i, 13);
        if !match_text(data, end, "\r\n") { return Result.Err(BAD_MESSAGE); }
        if end == i {
            if i + 2 != data.len() { return Result.Err(BAD_MESSAGE); }
            break;
        }
        let rc = add_line(headers, data, i, end);
        if rc != 0 { return Result.Err(rc); }
        i = end + 2;
    }
    return Result.Ok(headers);
}

fn framing(headers: Headers, request: bool): i64 {
    let cl = headers.count("content-length");
    let te = headers.count("transfer-encoding");
    if cl + te > 1 { return BAD_MESSAGE as i64; }
    if cl != 0 {
        return match headers.get("content-length") {
            Result.Ok(text) => content_length(text),
            Result.Err(e) => e as i64,
        };
    }
    if te != 0 {
        return match headers.get("transfer-encoding") {
            Result.Ok(text) => if equal_ascii(text, "chunked") { CHUNKED } else { BAD_MESSAGE as i64 },
            Result.Err(e) => e as i64,
        };
    }
    return if request { 0 } else { -2 };
}

// The complete header must end with the first empty line. Reject conflicting
// framing instead of guessing where a subsequent message might start.
pub fn parse_head(data: Array<u8>, request: bool): Result<Head, i32> {
    let size = data.len();
    if size > HEADER_LIMIT { return Result.Err(TOO_LARGE); }
    if size < 4 || !match_text(data, size - 4, "\r\n\r\n") { return Result.Err(BAD_MESSAGE); }
    let end = scan_byte(data, 0, 13);
    if end < 12 || !match_text(data, end, "\r\n") { return Result.Err(BAD_MESSAGE); }
    let headers = match parse_fields(data, end + 2) {
        Result.Ok(fields) => fields,
        Result.Err(e) => { return Result.Err(e); },
    };
    let length = framing(headers, request);
    if length < -2 { return Result.Err(length as i32); }
    if request {
        if headers.count("host") != 1 || !match_text(data, end - 9, " HTTP/1.1") { return Result.Err(BAD_MESSAGE); }
        let host = match headers.get("host") {
            Result.Ok(value) => value,
            Result.Err(e) => { return Result.Err(e); },
        };
        if host.contains("/") || host.contains("?") || host.contains("#") { return Result.Err(BAD_MESSAGE); }
        var absolute = String.new("http://");
        absolute.append_string(host);
        if !core.result.is_ok(core.url.parse(absolute)) { return Result.Err(BAD_MESSAGE); }
        let sep = scan_byte(data, 0, 32);
        if sep >= end - 9 { return Result.Err(BAD_MESSAGE); }
        let method = match decode_range(data, 0, sep) {
            Result.Ok(value) => value,
            Result.Err(e) => { return Result.Err(e); },
        };
        let target = match decode_range(data, sep + 1, end - 9) {
            Result.Ok(value) => value,
            Result.Err(e) => { return Result.Err(e); },
        };
        if !token(method) || !core.url.valid_target(encode(target)) { return Result.Err(BAD_MESSAGE); }
        return Result.Ok(Head.new(method, target, 0, headers, length));
    }
    if !match_text(data, 0, "HTTP/1.1 ") || end < 13 || data.at(12) != 32 { return Result.Err(BAD_MESSAGE); }
    let status = decimal(data, 9, 12, 599);
    if status < 100 || status > 599 { return Result.Err(BAD_MESSAGE); }
    var i: usize = 13;
    while i < end {
        let c = data.at(i);
        if (c < 32 && c != 9) || c == 127 { return Result.Err(BAD_MESSAGE); }
        i += 1;
    }
    if (status < 200 || status == 204) && length != -2 { return Result.Err(BAD_MESSAGE); }
    return Result.Ok(Head.new(String.new(""), String.new(""), status, headers, length));
}

fn chunk_size(line: Array<u8>): i64 {
    let end = scan_byte(line, 0, 59);
    if end == 0 { return BAD_MESSAGE as i64; }
    var i: usize = 0;
    var size: i64 = 0;
    while i < end {
        let c = line.at(i);
        var d: i64 = 0;
        if c >= 48 && c <= 57 { d = (c - 48) as i64; }
        else if c >= 65 && c <= 70 { d = (c - 55) as i64; }
        else if c >= 97 && c <= 102 { d = (c - 87) as i64; }
        else { return BAD_MESSAGE as i64; }
        if size > (9223372036854775807 - d) / 16 { return TOO_LARGE as i64; }
        size = size * 16 + d;
        i += 1;
    }
    while i < line.len() {
        if line.at(i) < 32 || line.at(i) == 127 { return BAD_MESSAGE as i64; }
        i += 1;
    }
    return size;
}

fn hex_size(var out: Array<u8>, n: usize) {
    if n >= 16 { hex_size(out, n / 16); }
    out.push(str_byte_at("0123456789abcdef", n % 16));
}

fn render_fields(var out: Array<u8>, headers: Headers, length: i64, omit_length: bool): i32 {
    if length < CHUNKED { return BAD_MESSAGE; }
    var i: usize = 0;
    while i < headers.len() {
        let name = headers.name(i);
        if equal_ascii(name, "connection") || equal_ascii(name, "transfer-encoding") ||
            equal_ascii(name, "content-length") || equal_ascii(name, "host") ||
            equal_ascii(name, "expect") || equal_ascii(name, "upgrade") { return BAD_MESSAGE; }
        let value = headers.value(i);
        if name.len() + value.len() > HEADER_LIMIT { return TOO_LARGE; }
        let key = encode(name);
        let text = encode(value);
        append_range(out, key, 0, key.len());
        push_text(out, ": ");
        append_range(out, text, 0, text.len());
        push_text(out, "\r\n");
        if out.len() > HEADER_LIMIT { return TOO_LARGE; }
        i += 1;
    }
    if !omit_length {
        if length == CHUNKED { push_text(out, "Transfer-Encoding: chunked\r\n"); }
        else {
            push_text(out, "Content-Length: ");
            append_number(out, length as usize);
            push_text(out, "\r\n");
        }
    }
    push_text(out, "Connection: close\r\n\r\n");
    if out.len() > HEADER_LIMIT { return TOO_LARGE; }
    return 0;
}

fn reason(status: usize): str {
    if status == 200 { return "OK"; }
    if status == 201 { return "Created"; }
    if status == 204 { return "No Content"; }
    if status == 400 { return "Bad Request"; }
    if status == 404 { return "Not Found"; }
    if status == 405 { return "Method Not Allowed"; }
    if status == 408 { return "Request Timeout"; }
    if status == 413 { return "Content Too Large"; }
    if status == 417 { return "Expectation Failed"; }
    if status == 500 { return "Internal Server Error"; }
    return "Response";
}

fn received(head: Head): Result<Head, i32> { return Result.Ok(head); }

// One exchange per connection. The buffered suffix after each delimiter is
// the beginning of the next field, chunk or body, including a partial CRLF.
pub class Connection {
    stream: Stream
    buffer: Array<u8>
    pos: usize
    used: usize
    incoming: i32
    remaining: usize
    separator: bool
    outgoing: i32
    unsent: usize
    head_only: bool

    new(stream: Stream) {
        self.stream = stream;
        self.buffer = core.io.buffer(8192);
        self.pos = 0;
        self.used = 0;
        self.incoming = 0;
        self.remaining = 0;
        self.separator = false;
        self.outgoing = 0;
        self.unsent = 0;
        self.head_only = false;
    }

    pub set_timeout(var self, ms: u64) { self.stream.set_timeout(ms); }
    pub close(var self) { self.stream.close(); }
    pub accept_tls(var self, chain: String, key: String): async Result<(), i32> {
        return core.tls.server(self.stream, chain, key);
    }

    fill(var self): async i32 {
        if self.pos < self.used { return 1; }
        self.pos = 0;
        self.used = 0;
        match self.stream.read(self.buffer) {
            Result.Err(e) => { return e; },
            Result.Ok(n) => { self.used = n; },
        };
        return if self.used == 0 { 0 } else { 1 };
    }

    line(var self, var out: Array<u8>, limit: usize): async i32 {
        let start = out.len();
        while true {
            let rc = self.fill();
            if rc < 0 { return rc; }
            if rc == 0 { return core.net.UNEXPECTED_EOF; }
            let first = self.pos;
            while self.pos < self.used && self.buffer.at(self.pos) != 10 { self.pos += 1; }
            if out.len() + (self.pos - first) + 1 > limit { return TOO_LARGE; }
            append_range(out, self.buffer, first, self.pos - first);
            if self.pos < self.used {
                if out.len() == start || out.at(out.len() - 1) != 13 { return BAD_MESSAGE; }
                self.pos += 1;
                out.push(10);
                break;
            }
        }
        return 0;
    }

    read_head(var self, request: bool): async Result<Head, i32> {
        var data: Array<u8> = [];
        while true {
            let before = data.len();
            let rc = self.line(data, HEADER_LIMIT);
            if rc != 0 { return Result.Err(rc); }
            if data.len() == before + 2 { break; }
        }
        return parse_head(data, request);
    }

    start_read(var self, length: i64) {
        if length == CHUNKED { self.incoming = CHUNKS; }
        else if length == -2 { self.incoming = UNTIL_EOF; }
        else if length == 0 { self.incoming = FINISHED; }
        else { self.incoming = FIXED; self.remaining = length as usize; }
    }

    pub read_request(var self): async Result<Head, i32> {
        if self.incoming != 0 || self.outgoing != 0 { return Result.Err(BAD_STATE); }
        let head = match self.read_head(true) {
            Result.Ok(value) => value,
            Result.Err(e) => { return Result.Err(e); },
        };
        self.head_only = head.method.equals(String.new("HEAD"));
        self.start_read(head.length);
        if head.headers.count("expect") != 0 {
            let expected = match head.headers.get("expect") {
                Result.Ok(text) => text,
                Result.Err(e) => { return Result.Err(e); },
            };
            if !equal_ascii(expected, "100-continue") || head.headers.count("expect") != 1 {
                self.reply(417, Headers.new(), core.io.buffer(0));
                return Result.Err(BAD_MESSAGE);
            }
            var interim: Array<u8> = [];
            push_text(interim, "HTTP/1.1 100 Continue\r\n\r\n");
            match self.stream.write_all(interim) {
                Result.Ok(_) => {},
                Result.Err(e) => { return Result.Err(e); },
            };
        }
        return received(head);
    }

    pub read_response(var self): async Result<Head, i32> {
        if self.incoming != 0 || self.outgoing != FINISHED { return Result.Err(BAD_STATE); }
        var interim: usize = 0;
        while interim < 16 {
            let head = match self.read_head(false) {
                Result.Ok(value) => value,
                Result.Err(e) => { return Result.Err(e); },
            };
            if head.status == 101 { return Result.Err(BAD_MESSAGE); }
            if head.status >= 200 {
                if self.head_only || head.status == 204 || head.status == 304 { self.start_read(0); }
                else { self.start_read(head.length); }
                return received(head);
            }
            interim += 1;
        }
        return Result.Err(TOO_LARGE);
    }

    next_chunk(var self): async i32 {
        var line: Array<u8> = [];
        if self.separator {
            let rc = self.line(line, 2);
            if rc != 0 { return rc; }
            line.clear();
        }
        let rc = self.line(line, 8192);
        if rc != 0 { return rc; }
        line.pop();
        line.pop();
        let size = chunk_size(line);
        if size < 0 { return size as i32; }
        self.remaining = size as usize;
        self.separator = true;
        if size == 0 {
            var trailers = Headers.new();
            var total: usize = 0;
            while true {
                line.clear();
                let status = self.line(line, HEADER_LIMIT - total);
                if status != 0 { return status; }
                total += line.len();
                if line.len() == 2 { break; }
                let code = add_line(trailers, line, 0, line.len() - 2);
                if code != 0 { return code; }
            }
            if trailers.count("content-length") != 0 || trailers.count("transfer-encoding") != 0 ||
                trailers.count("host") != 0 { return BAD_MESSAGE; }
            self.incoming = FINISHED;
        }
        return 0;
    }

    // Zero denotes a complete body. A short read is an ordinary data block.
    pub read_body(var self, var out: Array<u8>): async Result<usize, i32> {
        if self.incoming == 0 || out.len() == 0 { return Result.Err(BAD_STATE); }
        if self.incoming == CHUNKS && self.remaining == 0 {
            let rc = self.next_chunk();
            if rc != 0 { return Result.Err(rc); }
        }
        if self.incoming == FINISHED { return Result.Ok(0); }
        let status = self.fill();
        if status < 0 { return Result.Err(status); }
        if status == 0 {
            if self.incoming != UNTIL_EOF { return Result.Err(core.net.UNEXPECTED_EOF); }
            self.incoming = FINISHED;
            return Result.Ok(0);
        }
        var count = self.used - self.pos;
        if count > out.len() { count = out.len(); }
        if self.incoming != UNTIL_EOF && count > self.remaining { count = self.remaining; }
        core.bytes.copy_range(out, 0, self.buffer, self.pos, count);
        self.pos += count;
        if self.incoming != UNTIL_EOF {
            self.remaining -= count;
            if self.remaining == 0 && self.incoming == FIXED { self.incoming = FINISHED; }
        }
        return Result.Ok(count);
    }

    pub collect(var self, limit: usize): async Result<Array<u8>, i32> {
        if self.incoming == FIXED && self.remaining > limit { return Result.Err(TOO_LARGE); }
        var data: Array<u8> = [];
        var part = core.io.buffer(8192);
        while true {
            let n = match self.read_body(part) {
                Result.Ok(count) => count,
                Result.Err(e) => { return Result.Err(e); },
            };
            if n == 0 { break; }
            if n > limit - data.len() { return Result.Err(TOO_LARGE); }
            append_range(data, part, 0, n);
        }
        return Result.Ok(data);
    }

    begin(var self, var data: Array<u8>, headers: Headers, length: i64, omit: bool): async Result<(), i32> {
        if self.outgoing != 0 { return Result.Err(BAD_STATE); }
        let rc = render_fields(data, headers, length, omit);
        if rc != 0 { return Result.Err(rc); }
        match self.stream.write_all(data) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        if omit { self.outgoing = FIXED; }
        else if length == CHUNKED { self.outgoing = CHUNKS; }
        else { self.outgoing = FIXED; self.unsent = length as usize; }
        return Result.Ok(());
    }

    pub begin_request(var self, method: str, url: Url, headers: Headers, length: i64): async Result<(), i32> {
        if self.incoming != 0 || !token(String.new(method)) { return Result.Err(BAD_MESSAGE); }
        let host = url.authority();
        let target = encode(url.target);
        if !visible(host) || host.contains(" ") || host.contains("\t") || !core.url.valid_target(target) {
            return Result.Err(BAD_MESSAGE);
        }
        let authority = encode(host);
        var data: Array<u8> = [];
        push_text(data, method);
        data.push(32);
        append_range(data, target, 0, target.len());
        push_text(data, " HTTP/1.1\r\nHost: ");
        append_range(data, authority, 0, authority.len());
        push_text(data, "\r\n");
        self.head_only = method == "HEAD";
        return self.begin(data, headers, length, false);
    }

    pub begin_response(var self, status: usize, headers: Headers, length: i64): async Result<(), i32> {
        if status < 200 || status > 599 { return Result.Err(BAD_MESSAGE); }
        let omit = status == 204 || status == 304;
        if omit && length != 0 { return Result.Err(BAD_MESSAGE); }
        var data: Array<u8> = [];
        push_text(data, "HTTP/1.1 ");
        append_number(data, status);
        data.push(32);
        push_text(data, reason(status));
        push_text(data, "\r\n");
        return self.begin(data, headers, length, omit);
    }

    pub write_body(var self, data: Array<u8>): async Result<(), i32> {
        if self.outgoing != FIXED && self.outgoing != CHUNKS { return Result.Err(BAD_STATE); }
        if data.len() == 0 { return Result.Ok(()); }
        if self.outgoing == FIXED {
            if data.len() > self.unsent { return Result.Err(BAD_STATE); }
            self.unsent -= data.len();
        }
        if self.head_only && self.incoming != 0 { return Result.Ok(()); }
        if self.outgoing == CHUNKS {
            var prefix: Array<u8> = [];
            hex_size(prefix, data.len());
            push_text(prefix, "\r\n");
            match self.stream.write_all(prefix) {
                Result.Err(e) => { return Result.Err(e); },
                Result.Ok(_) => {},
            };
        }
        match self.stream.write_all(data) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        if self.outgoing == CHUNKS {
            let end: Array<u8> = [13, 10];
            return self.stream.write_all(end);
        }
        return Result.Ok(());
    }

    pub finish(var self): async Result<(), i32> {
        if self.unsent != 0 || (self.outgoing != CHUNKS && self.outgoing != FIXED) { return Result.Err(BAD_STATE); }
        if self.outgoing == CHUNKS && !(self.head_only && self.incoming != 0) {
            let end: Array<u8> = [48, 13, 10, 13, 10];
            match self.stream.write_all(end) {
                Result.Err(e) => { return Result.Err(e); },
                Result.Ok(_) => {},
            };
        }
        self.outgoing = FINISHED;
        return Result.Ok(());
    }

    pub reply(var self, status: usize, headers: Headers, data: Array<u8>): async Result<(), i32> {
        match self.begin_response(status, headers, data.len() as i64) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        match self.write_body(data) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
        return self.finish();
    }

    pub reply_json(var self, status: usize, value: core.json.Value): async Result<(), i32> {
        var headers = Headers.new();
        headers.add(String.new("Content-Type"), String.new("application/json"));
        let data = core.json.encode(value);
        return self.reply(status, headers, data);
    }
}

pub class Response {
    pub head: Head
    pub body: Array<u8>
    new(head: Head, body: Array<u8>) { self.head = head; self.body = body; }

    pub json(self): Result<core.json.Value, i32> { return core.json.decode(self.body); }
}

pub fn open(url: Url, timeout_ms: u64, trust: String): async Result<Connection, i32> {
    let stream = match dial_host(url.host, url.port, timeout_ms) {
        Result.Ok(value) => value,
        Result.Err(e) => { return Result.Err(e); },
    };
    var stream;
    if url.secure {
        match core.tls.client(stream, url.host, trust) {
            Result.Err(e) => { return Result.Err(e); },
            Result.Ok(_) => {},
        };
    }
    return Result.Ok(Connection.new(stream));
}

pub fn request(method: str, url: Url, headers: Headers, data: Array<u8>, limit: usize,
               timeout_ms: u64, trust: String): async Result<Response, i32> {
    let conn = match open(url, timeout_ms, trust) {
        Result.Ok(value) => value,
        Result.Err(e) => { return Result.Err(e); },
    };
    var conn;
    match conn.begin_request(method, url, headers, data.len() as i64) {
        Result.Err(e) => { return Result.Err(e); },
        Result.Ok(_) => {},
    };
    match conn.write_body(data) {
        Result.Err(e) => { return Result.Err(e); },
        Result.Ok(_) => {},
    };
    match conn.finish() {
        Result.Err(e) => { return Result.Err(e); },
        Result.Ok(_) => {},
    };
    let head = match conn.read_response() {
        Result.Ok(value) => value,
        Result.Err(e) => { return Result.Err(e); },
    };
    return match conn.collect(limit) {
        Result.Ok(bytes) => Result.Ok(Response.new(head, bytes)),
        Result.Err(e) => Result.Err(e),
    };
}

pub fn get(url: Url, limit: usize, timeout_ms: u64): async Result<Response, i32> {
    let headers = Headers.new();
    let empty: Array<u8> = [];
    let trust = String.new("");
    return request("GET", url, headers, empty, limit, timeout_ms, trust);
}

// Return false to stop admission after this response. Other active handlers
// retain their connections and finish before serve returns.
pub interface Handler {
    fn handle(self, var conn: Connection, head: Head): async bool;
}

pub class Server {
    listener: Listener
    handler: Handler
    stopped: AtomicBool
    started: AtomicBool
    chain: str
    key: str
    secure: bool

    new(listener: Listener, handler: Handler) {
        self.listener = listener;
        self.handler = handler;
        self.stopped = AtomicBool.new(false);
        self.started = AtomicBool.new(false);
        self.chain = "";
        self.key = "";
        self.secure = false;
    }

    pub enable_tls(var self, chain: str, key: str) {
        self.secure = true;
        self.chain = chain;
        self.key = key;
    }

    pub stop(self) {
        self.stopped.store(true);
        self.listener.close();
    }

    exchange(self, stream: Stream, timeout_ms: u64): async {
        var conn = Connection.new(stream);
        conn.set_timeout(timeout_ms);
        if self.secure {
            let chain = String.new(self.chain);
            let key = String.new(self.key);
            match conn.accept_tls(chain, key) {
                Result.Err(_) => { return; },
                Result.Ok(_) => {},
            };
        }
        match conn.read_request() {
            Result.Err(e) => {
                if e == core.net.TIMED_OUT { conn.set_timeout(100); }
                let status: usize = if e == core.net.TIMED_OUT { 408 } else { 400 };
                conn.reply(status, Headers.new(), core.io.buffer(0));
            },
            Result.Ok(head) => {
                if !self.handler.handle(conn, head) { self.stop(); }
            },
        };
    }

    dispatch(self, workers: usize, timeout_ms: u64): async i32 {
        if workers == 1 {
            while !self.stopped.load() {
                match self.listener.accept(25) {
                    Result.Ok(client) => { self.exchange(client, timeout_ms); },
                    Result.Err(code) => {
                        if self.stopped.load() { return 0; }
                        if code != core.net.TIMED_OUT {
                            self.stop();
                            return code;
                        }
                    },
                };
            }
            return 0;
        }
        let half = workers / 2;
        let child = spawn(self.dispatch(half, timeout_ms));
        let other = self.dispatch(workers - half, timeout_ms);
        let first = child.join();
        return if first != 0 { first } else { other };
    }

    pub serve(self, workers: usize, timeout_ms: u64): async Result<(), i32> {
        if workers == 0 || timeout_ms == 0 { return Result.Err(-1); }
        if self.started.swap(true) { return Result.Err(BAD_STATE); }
        let status = self.dispatch(workers, timeout_ms);
        if status != 0 { return Result.Err(status); }
        return Result.Ok(());
    }
}
