use core.string.String;
use core.result.Result;
use core.bytes.{push_text, scan_byte};
use core.utf8.{encode, decode_range};

pub const INVALID_URL: i32 = -28;

fn hex(c: u8): u8 {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 65 && c <= 70 { return c - 55; }
    if c >= 97 && c <= 102 { return c - 87; }
    return 255;
}

fn unreserved(c: u8): bool {
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) ||
        c == 45 || c == 46 || c == 95 || c == 126;
}

fn escape(var out: Array<u8>, text: String, form: bool) {
    var i: usize = 0;
    while i < text.len() {
        let c = text.at(i);
        if unreserved(c) { out.push(c + 0); }
        else if form && c == 32 { out.push(43); }
        else {
            out.push(37);
            out.push(str_byte_at("0123456789ABCDEF", (c / 16) as usize));
            out.push(str_byte_at("0123456789ABCDEF", (c % 16) as usize));
        }
        i += 1;
    }
}

fn string(data: Array<u8>, start: usize, end: usize): String {
    return match decode_range(data, start, end) {
        Result.Ok(value) => value,
        Result.Err(_) => { assert(false); return String.new(""); },
    };
}

pub fn percent_encode(text: String): String {
    var out: Array<u8> = [];
    escape(out, text, false);
    return string(out, 0, out.len());
}

fn unescape(data: Array<u8>, start: usize, end: usize, form: bool): Result<String, i32> {
    var out: Array<u8> = [];
    var i = start;
    while i < end {
        let c = data.at(i);
        if c == 37 {
            if end - i < 3 { return Result.Err(INVALID_URL); }
            let a = hex(data.at(i + 1));
            let b = hex(data.at(i + 2));
            if a > 15 || b > 15 { return Result.Err(INVALID_URL); }
            out.push(a * 16 + b);
            i += 2;
        } else if c == 43 && form { out.push(32); }
        else { out.push(c + 0); }
        i += 1;
    }
    return core.utf8.decode(out);
}

pub fn percent_decode(text: String): Result<String, i32> {
    let data = encode(text);
    return unescape(data, 0, data.len(), false);
}

// Form parameters retain insertion order, repeated keys and empty values.
pub class Query {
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

    pub add(var self, name: String, value: String) {
        self.names.push(name);
        self.values.push(value);
    }

    pub get(self, name: String): Result<String, i32> {
        var i: usize = 0;
        while i < self.len() {
            if self.names.at(i).equals(name) { return Result.Ok(self.value(i)); }
            i += 1;
        }
        return Result.Err(-2);
    }

    pub encoded(self): String {
        var out: Array<u8> = [];
        var i: usize = 0;
        while i < self.len() {
            if i != 0 { out.push(38); }
            escape(out, self.names.at(i), true);
            out.push(61);
            escape(out, self.values.at(i), true);
            i += 1;
        }
        return string(out, 0, out.len());
    }
}

pub fn parse_query(text: String): Result<Query, i32> {
    var query = Query.new();
    let data = encode(text);
    var i: usize = 0;
    while i < data.len() {
        let end = scan_byte(data, i, 38);
        if i < end {
            var sep = i;
            while sep < end && data.at(sep) != 61 { sep += 1; }
            let name = match unescape(data, i, sep, true) {
                Result.Ok(key) => key,
                Result.Err(e) => { return Result.Err(e); },
            };
            if sep < end { sep += 1; }
            match unescape(data, sep, end, true) {
                Result.Ok(value) => { query.add(name, value); },
                Result.Err(e) => { return Result.Err(e); },
            };
        }
        i = end + 1;
    }
    return Result.Ok(query);
}

pub class Url {
    pub secure: bool
    pub host: String
    pub port: usize
    pub target: String
    pub fragment: String

    new(secure: bool, host: String, port: usize, target: String, fragment: String) {
        self.secure = secure;
        self.host = host;
        self.port = port;
        self.target = target;
        self.fragment = fragment;
    }

    pub authority(self): String {
        var out = String.new("");
        if self.host.contains(":") { out.append("["); }
        out.append_string(self.host);
        if self.host.contains(":") { out.append("]"); }
        if (self.secure && self.port != 443) || (!self.secure && self.port != 80) {
            out.append(":");
            out.append(core.strconv.format_u64(self.port as u64));
        }
        return out;
    }

    pub path(self): Result<String, i32> { return target_path(self.target); }
    pub query(self): Result<Query, i32> { return target_query(self.target); }

    pub encoded(self): String {
        var out = String.new(if self.secure { "https://" } else { "http://" });
        out.append_string(self.authority());
        out.append_string(self.target);
        if self.fragment.len() > 0 { out.append("#"); out.append_string(self.fragment); }
        return out;
    }
}

pub fn target_path(target: String): Result<String, i32> {
    let raw = encode(target);
    return unescape(raw, 0, scan_byte(raw, 0, 63), false);
}

pub fn target_query(target: String): Result<Query, i32> {
    let data = encode(target);
    let at = scan_byte(data, 0, 63);
    if at == data.len() { return Result.Ok(Query.new()); }
    let raw = string(data, at + 1, data.len());
    return parse_query(raw);
}

pub fn valid_target(data: Array<u8>): bool {
    if data.len() == 0 || data.at(0) != 47 { return false; }
    var i: usize = 0;
    while i < data.len() {
        let c = data.at(i);
        if c <= 32 || c == 127 || c == 35 || c == 92 { return false; }
        if c == 37 {
            if data.len() - i < 3 || hex(data.at(i + 1)) > 15 || hex(data.at(i + 2)) > 15 { return false; }
            i += 2;
        }
        i += 1;
    }
    return true;
}

fn scheme(data: Array<u8>, pattern: str): bool {
    if data.len() < str_byte_len(pattern) { return false; }
    var i: usize = 0;
    while i < str_byte_len(pattern) {
        var c = data.at(i) + 0;
        if c >= 65 && c <= 90 { c += 32; }
        if c != str_byte_at(pattern, i) { return false; }
        i += 1;
    }
    return true;
}

// Absolute HTTP URLs. Keep the escaped request target separate from the
// display path so an encoded slash cannot change the outgoing request.
pub fn parse(text: String): Result<Url, i32> {
    let data = encode(text);
    let secure = scheme(data, "https://");
    if !secure && !scheme(data, "http://") { return Result.Err(INVALID_URL); }
    var i: usize = if secure { 8 } else { 7 };
    if i == data.len() { return Result.Err(INVALID_URL); }
    var start = i;
    var end = i;
    if data.at(i) == 91 {
        start += 1;
        end = scan_byte(data, start, 93);
        if end == data.len() { return Result.Err(INVALID_URL); }
        let literal = string(data, start, end);
        match core.net.ip(literal, 0) {
            Result.Ok(address) => { if address.family != 6 { return Result.Err(INVALID_URL); } },
            Result.Err(_) => { return Result.Err(INVALID_URL); },
        };
        i = end + 1;
    } else {
        while i < data.len() && unreserved(data.at(i)) { i += 1; }
        end = i;
    }
    if start == end { return Result.Err(INVALID_URL); }
    var port: usize = if secure { 443 } else { 80 };
    if i < data.len() && data.at(i) == 58 {
        i += 1;
        port = 0;
        while i < data.len() && data.at(i) >= 48 && data.at(i) <= 57 {
            port = port * 10 + ((data.at(i) - 48) as usize);
            if port > 65535 { return Result.Err(INVALID_URL); }
            i += 1;
        }
        if port == 0 { return Result.Err(INVALID_URL); }
    }
    let hash = scan_byte(data, i, 35);
    var raw: Array<u8> = [];
    if i == hash || data.at(i) == 63 { raw.push(47); }
    core.bytes.append_range(raw, data, i, hash - i);
    if !valid_target(raw) { return Result.Err(INVALID_URL); }
    var fragment = String.new("");
    if hash < data.len() { fragment = string(data, hash + 1, data.len()); }
    return Result.Ok(Url.new(secure, string(data, start, end), port, string(raw, 0, raw.len()), fragment));
}
